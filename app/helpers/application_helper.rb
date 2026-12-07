module ApplicationHelper
  # TRAINING_SITE=true in the box's .env marks a demo / training install that holds practice data
  # only. The sign-in page then says so, loudly — staff have landed on a demo while looking for
  # their organization's real site and spent an afternoon failing to sign in. Off unless set.
  def training_site?
    ENV['TRAINING_SITE'].to_s.strip.match?(/\A(1|true|yes|on)\z/i)
  end

  def flash_alert
    if notice
      { 'message-type': 'notice', 'message': notice }
    elsif alert
      { 'message-type': 'alert', 'message': alert }
    else
      {}
    end
  end

  def notification_client_exit(day)
    if day == 90
      t('.client_is_end_ec_today', count: @notification.ec_notification(day).count)
    else
      t('.client_is_about_to_end_ec', count: @notification.ec_notification(day).count, day_count: 90 - day)
    end
  end

  def authorized_body
    'unauthorized-background' unless user_signed_in?
  end

  def status_style(status)
    variant = case status
              when 'Referred' then :danger
              when 'Investigating' then :warning
              else :primary
              end
    cl_badge(status, variant)
  end

  # BS5 chokepoint (POAM-017g): every colored status pill renders through here. THE FLIP
  # switched this one method from the BS3 'label label-*' shape to BS5 'badge text-bg-*'
  # (instead of a view sweep). The variant allowlist also keeps model data out of the class
  # attribute entirely (this retired the Brakeman AttributeBuilder pins on the old inline
  # `label label-#{...}` call sites). BS5 has no `text-bg-default`, so the BS3 light-gray
  # `label-default` maps to `text-bg-light`.
  CL_BADGE_VARIANTS = %w[default primary success info warning danger].freeze
  CL_BADGE_BS5 = { 'default' => 'light' }.freeze

  def cl_badge(text, variant, tag: :span)
    variant = variant.to_s
    variant = 'default' unless CL_BADGE_VARIANTS.include?(variant)
    bs5 = CL_BADGE_BS5.fetch(variant, variant)
    content_tag(tag, text, class: "badge text-bg-#{bs5}")
  end

  def human_boolean(boolean)
    boolean ? 'Yes' : 'No'
  end

  def family_type_label(value)
    Family.type_label(value)
  end

  def current_url(new_params)
    # Rails 5 cannot serialize raw ActionController::Parameters nested in url_for options
    # ("unable to convert unpermitted parameters to hash"); sanitize to a plain hash first.
    url_for params: params.to_unsafe_h.merge(new_params)
  end

  # UX round 3 (D2/R8) — .ibox classes with the server-side "start collapsed" state for empty
  # sections. Pair with shared/_ibox_collapse_link (pass the same collapsed: flag).
  def ibox_classes(collapsed: false, extra: nil)
    ['ibox', ('collapsed' if collapsed), extra].compact.join(' ')
  end

  def remove_link(object, associated_objects = {}, btn_size = 'btn-xs')
    btn_status = associated_objects.values.sum.zero? ? nil : 'disabled'
    link_to(object, method: 'delete',  data: { confirm: t('.are_you_sure') }, class: "btn btn-outline btn-danger #{btn_size} #{btn_status}", 'aria-label': t('shared.actions.delete', default: 'Delete')) do
      fa_icon('trash', 'aria-hidden': true)
    end
  end

  def clients_menu_active
    names = %w(clients tasks assessments case_notes cases leave_programs client_enrollments client_enrollment_trackings client_advanced_searches)
    'active' if names.include?(controller_name) && params[:family_id].nil?
  end

  def families_menu_active
    names = %w(families family_custom_fields cases)
    'active' if names.include?(controller_name) && params[:client_id].nil?
  end

  def users_menu_active
    names = %w(users user_custom_fields)
    any_active_menu(names)
  end

  def partners_menu_active
    names = %w(partners partner_custom_fields)
    any_active_menu(names)
  end

  def account_menu_active
    if :devise_controller? && params[:id].blank?
      'active' if action_name == 'edit' || action_name == 'update'
      ''
    end
  end

  def any_active_menu(names)
    'active' if names.include? controller_name
  end

  def active_menu(name, alter_name = '')
    controller_name == name || controller_name == alter_name ? 'active' : nil
  end

  def hidden_class(bool)
    'd-none' if bool # POAM-017g flip: BS3 .hidden -> BS5 .d-none
  end

  def exit_modal_class(bool)
    bool ? 'exitFromCif' : 'exitFromCase'
  end

  def dynamic_third_party_cols(user)
    if user.admin? || user.strategic_overviewer?
      'col-xs-12'
    elsif user.any_case_manager?
      'col-xs-12'
    elsif user.able_manager?
      'col-sm-6'
    elsif user.case_worker?
      'col-sm-4'
    end
  end

  def error_notification(f)
    content_tag(:div, t('review_problem'), class: 'alert alert-danger') if f.error_notification.present?
  end

  def able_related_info(value)
    'able-related-info' if %w(illness disability).any? { |w| value.include?(w) }
  end

  def clients_controller?
    controller_name == 'clients'
  end

  def date_format(date)
    date.strftime('%d %B, %Y') if date.present?
  end

  def date_time_format(date_time)
    # Data-task batch (2026-07): app time zone (was a Cambodia-era 'Bangkok' hardcode).
    date_time.in_time_zone.strftime('%d %B, %Y %H:%M:%S')
  end

  def ability_to_write(object)
    'disabled' if cannot? :write, object
  end

  def ability_to_update(object)
    'disabled' if cannot? :update, object
  end

  def ability_to_delete(object)
    'disabled' if cannot? :delete, object
  end

  def required?(bool)
    'required' if bool
  end

  def strategic_overviewer?
    current_user.strategic_overviewer?
  end

  def entity_name(entity)
    entity.name.present? ? entity.name : 'Unknown'
  end

  def progarm_stream_action
    ['show', 'report']
  end

  def error_message(controller_name, field_message = '')
    if %(client_enrollments leave_programs client_enrollment_trackings).include?(controller_name)
      content_tag(:span, t('cannot_be_blank'), class: 'help-block hidden', data: { email: I18n.t('client_enrollments.form.not_an_email') })
    else
      content_tag(:span, field_message, class: 'help-block')
    end
  end
end
