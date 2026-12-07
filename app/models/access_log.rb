# frozen_string_literal: true

# AccessLog — the read-access + security-event audit store.
# FedRAMP AU-2/AU-12 (audit the access events themselves; paper_trail already
# covers the CHANGE audit in Postgres). SOC2 CC7.2/CC7.3.
#
# WHY Mongo (not Postgres/paper_trail): this is an append-only, high-volume,
# read-side trail; it lives in the shared history/audit Mongo db alongside the
# *_history models. Postgres is Apartment schema-per-tenant, but Mongo is ONE
# shared database -> we MUST tenant-isolate by hand (AU-9). We do it the same way
# ClientHistory does: a `tenant` field + a default_scope that pins reads/writes to
# the current org. A naive Mongo model with no tenant scope would leak audit rows
# across orgs, which is exactly the AU-9 risk this control is meant to close.
#
# Organization.current is nil outside a tenant (rails console, some Sidekiq jobs)
# -> use try(:short_name) in BOTH the default_scope and the field default lambda so
# the tenant resolution NEVER raises. A nil tenant simply means "unscoped context";
# it must not blow up logging.
class AccessLog
  include Mongoid::Document
  # Created-only timestamp: an audit row is born and never updated -> there is no
  # meaningful updated_at on an append-only record (and writing one would imply
  # mutability we explicitly forbid below).
  include Mongoid::Timestamps::Created

  # How far back the shadow-divergence REVIEW surfaces look (Security Enforcement console +
  # Access Review report). The rows themselves are append-only and kept per the retention
  # policy — this only scopes the READINESS reports: "what would break based on RECENT
  # usage". Without a window, a fixed finding's historical rows sat in the last-200 query
  # forever and the console kept reporting a would-403 that could no longer happen
  # (found 2026-07-12 via client_advanced_searches).
  SHADOW_REVIEW_WINDOW = 14.days

  # AU-9: pin every query to the current tenant. try(:short_name) tolerates a nil
  # Organization.current (console/jobs) without raising.
  default_scope { where(tenant: Organization.current.try(:short_name)) }

  field :tenant,        type: String, default: -> { Organization.current.try(:short_name) }

  # event_type taxonomy (the ONE coherent vocabulary shared by every write path):
  #   "read"             — a successful show/index of a sensitive resource
  #   "login_failure"    — a failed authentication attempt. metadata["factor"] separates a bad
  #                        password ("password") from a bad OTP/recovery code ("second_factor").
  #   "session_timeout"  — an idle session expired (devise :timeoutable). NOT an auth failure: no
  #                        credential was presented. Split out so AC-7 unsuccessful-logon evidence
  #                        is not inflated by benign expiries. Always unattributed (see
  #                        config/initializers/warden_audit.rb).
  #   "account_locked"   — the attempted account is now locked out
  #   "mfa_reset"        — an administrator cleared ANOTHER user's TOTP enrollment (users#reset_two_factor).
  #                        user_* is the acting admin; metadata carries target_user_id + had_mfa only.
  #   "access_denied"    — an authenticated user was refused (CanCan/Pundit)
  #   "record_destroyed" — a successful destroy of a primary record (Phase 6, AU-2; values-free)
  #   "account_disabled" — an inactive account auto-disabled by accounts:disable_inactive (Phase 6)
  #   "record_exported"  — a subject-access export written by privacy:subject_access_export (Phase 6)
  #   "tier5_sidecar_shadow" — HISTORICAL (POAM-024 A3 shadow window, retired at the A4 cutover):
  #                        a values-free legacy-vs-sidecar search divergence. Existing rows remain.
  field :event_type,    type: String

  field :user_id,       type: Integer  # nullable (unauthenticated events have no user)
  # DENORMALIZED actor handle: we keep the email on the row so the trail survives
  # the User being deleted. This is the ONE identifier we are allowed to store —
  # never any record CONTENTS (names/DOB/notes); only ids/types below.
  field :user_email,    type: String

  field :resource_type, type: String   # e.g. "Client" (nullable)
  field :resource_id,   type: String   # nullable; String so it tolerates non-int ids
  field :controller,    type: String
  field :action,        type: String
  field :http_method,   type: String
  field :path,          type: String
  field :remote_ip,     type: String
  field :request_id,    type: String
  # metadata carries ONLY non-sensitive context (attempted_email, reason, source,
  # factor, warden message). NEVER stuff record attributes (names/DOB/notes) here —
  # there is no structural guard, so this is a hard review rule.
  field :metadata,      type: Hash, default: {}

  # Query paths the SOC2/FedRAMP reviewer actually runs: recent events per tenant,
  # a user's activity, and "who touched this resource".
  index({ tenant: 1, created_at: -1 })
  index({ tenant: 1, user_id: 1, created_at: -1 })
  index({ tenant: 1, resource_type: 1, resource_id: 1 })

  # AU-11: age-based selection used by the sanctioned retention purge
  # (lib/tasks/audit.rake). Mongoid criteria; composes on top of the tenant
  # default_scope OR on .unscoped (the purge runs unscoped to span all tenants).
  # to_i coerces the rake/ENV string form of DAYS.
  scope :older_than, ->(days) { where(:created_at.lt => days.to_i.days.ago) }

  # WORM at the app layer: an audit row is immutable once written. True WORM is an
  # infra hand-off (storage-level retention lock), but the app must never mutate or
  # delete a row in normal flow -> raise on update/destroy. The retention purge
  # (lib/tasks/audit.rake) is the ONE sanctioned removal path and uses delete_all,
  # which skips these callbacks by design.
  before_update  { raise RuntimeError, "AccessLog is append-only; rows cannot be updated" }
  before_destroy { raise RuntimeError, "AccessLog is append-only; rows cannot be destroyed (use the sanctioned retention purge)" }

  class << self
    # Record a successful READ (show/index) from a controller instance. AU-2/AU-12.
    # Pulls everything from the controller's request + current_user; stores ONLY
    # ids/types (never contents). Resilient: a logging failure must never 500 a
    # request, so the whole body is rescued and downgraded to a Rails.logger.error.
    def record_read!(controller)
      req  = controller.request
      user = controller.respond_to?(:current_user) ? controller.current_user : nil

      attrs = {
        event_type:    "read",
        user_id:       user.try(:id),
        user_email:    user.try(:email),
        resource_type: derive_resource_type(controller),
        resource_id:   controller.params[:id].presence,
        controller:    controller.controller_name,
        action:        controller.action_name,
        http_method:   req.request_method,
        path:          req.fullpath,
        remote_ip:     req.remote_ip,
        request_id:    req.request_id
      }

      write!(attrs)
    rescue => e
      # Never let auditing break the request it is auditing.
      Rails.logger.error("[AccessLog] record_read! failed: #{e.class}: #{e.message}")
      nil
    end

    # Record a successful destroy of a primary record (Phase 6 deletion lifecycle, AU-2; #93).
    # Values-free by construction: ids/types only, never record contents. Call from the destroy
    # action's SUCCESS branch (a blocked/guarded destroy is not a deletion and writes nothing).
    # Same resilience contract as record_read! — auditing never breaks the request.
    def record_destroyed!(controller, resource)
      req  = controller.request
      user = controller.respond_to?(:current_user) ? controller.current_user : nil
      # Unwrap a Draper decorator (clients#destroy holds a decorated @client) so the
      # row records the MODEL class, not "ClientDecorator".
      record = resource.respond_to?(:model) ? resource.model : resource

      write!(
        event_type:    "record_destroyed",
        user_id:       user.try(:id),
        user_email:    user.try(:email),
        resource_type: record.class.name,
        resource_id:   record.id.to_s,
        controller:    controller.controller_name,
        action:        controller.action_name,
        http_method:   req.request_method,
        path:          req.fullpath,
        remote_ip:     req.remote_ip,
        request_id:    req.request_id
      )
    rescue => e
      Rails.logger.error("[AccessLog] record_destroyed! failed: #{e.class}: #{e.message}")
      nil
    end

    # Record a REQUEST-LESS system event (Phase 6, #95): scheduled/rake maintenance actions like
    # account_disabled that happen outside any HTTP request (every other writer demands one).
    # Values-free metadata contract applies. Same never-raise resilience.
    def system_event!(event_type:, user: nil, metadata: {})
      write!(
        event_type: event_type,
        user_id:    user.try(:id),
        user_email: user.try(:email),
        controller: nil,
        action:     nil,
        path:       nil,
        metadata:   (metadata || {}).merge('source' => 'system')
      )
    rescue => e
      Rails.logger.error("[AccessLog] system_event! failed: #{e.class}: #{e.message}")
      nil
    end

    # Record a security event (login_failure / account_locked / access_denied) from
    # a raw ActionDispatch::Request (Warden hook has env, the rescues have request).
    # user is optional — unauthenticated failures have none. Same resilience contract.
    # scrub_query: true logs the query-string-free path — for GET surfaces whose params
    # carry PII values (the client_compare_probe name fields), keeping AU-3 values-free.
    def security_event!(event_type:, request:, user: nil, metadata: {}, scrub_query: false)
      attrs = {
        event_type:  event_type,
        user_id:     user.try(:id),
        user_email:  user.try(:email),
        controller:  (request.params[:controller] if request.respond_to?(:params)),
        action:      (request.params[:action] if request.respond_to?(:params)),
        http_method: request.request_method,
        path:        scrub_query ? request.path : request.fullpath,
        remote_ip:   request.remote_ip,
        request_id:  request.request_id,
        metadata:    metadata || {}
      }

      write!(attrs)
    rescue => e
      Rails.logger.error("[AccessLog] security_event! failed: #{e.class}: #{e.message}")
      nil
    end

    private

    # Single write seam: persist to Mongo AND emit one compact structured JSON line
    # to Rails.logger so the event also lands in the lograge JSON stream / WORM sink
    # (AU-3). Defense in depth: even if Mongo is unavailable, the line survives.
    def write!(attrs)
      log = create!(attrs)
      Rails.logger.info(audit_line(log).to_json)
      log
    end

    # Compact, content-free JSON for the log sink. tag lets a downstream pipeline
    # filter audit lines out of the request-log noise.
    def audit_line(log)
      {
        tag:           "access_log",
        event_type:    log.event_type,
        tenant:        log.tenant,
        user_id:       log.user_id,
        user_email:    log.user_email,
        resource_type: log.resource_type,
        resource_id:   log.resource_id,
        controller:    log.controller,
        action:        log.action,
        http_method:   log.http_method,
        path:          log.path,
        remote_ip:     log.remote_ip,
        request_id:    log.request_id,
        created_at:    log.created_at.try(:iso8601)
      }
    end

    # Derive "Client" from a ClientsController without depending on a specific ivar
    # name across the four controllers (briefing: do NOT depend on @client/@assessment/...).
    # controller_name is e.g. "clients" -> "Client"; "progress_notes" -> "ProgressNote".
    def derive_resource_type(controller)
      controller.controller_name.classify
    rescue
      nil
    end
  end
end
