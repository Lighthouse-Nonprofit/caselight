# frozen_string_literal: true
require 'rails_helper'

# Owner ask (2026-08): admins can clear a lockout and reset another user's password.
RSpec.describe 'Admin user management', type: :request do
  include Devise::Test::IntegrationHelpers

  let!(:admin)  { create(:user, roles: 'admin') }
  let!(:target) { create(:user, roles: 'case worker') }
  before { sign_in admin }

  it 'unlocks a locked account' do
    target.lock_access!
    expect(target.reload.access_locked?).to be(true)
    patch user_unlock_path(target)
    expect(target.reload.access_locked?).to be(false)
  end

  it 'resets a password to a new temporary one and surfaces it once' do
    old_digest = target.encrypted_password
    patch user_reset_password_path(target)
    expect(target.reload.encrypted_password).not_to eq(old_digest)
    follow_redirect!
    expect(flash[:notice]).to match(/Temporary password/i)
  end

  # 2026-12: a case worker with a lost / wrong phone needed a maintainer on the rails console.
  describe 'two-factor reset' do
    let(:enroll) do
      lambda do |user|
        user.update!(otp_secret: User.generate_otp_secret, otp_required_for_login: true)
        user.generate_otp_backup_codes!
        user.save!
      end
    end

    it 'clears the enrollment, keeps the password, and records a values-free security event' do
      enroll.call(target)
      digest = target.reload.encrypted_password
      expect(AccessLog).to receive(:security_event!).with(
        hash_including(event_type: 'mfa_reset', user: admin,
                       metadata: { 'target_user_id' => target.id, 'had_mfa' => true })
      ).and_call_original

      patch user_reset_two_factor_path(target)

      expect(response.location).to include(user_path(target))
      target.reload
      expect(target.two_factor_enabled?).to be(false)
      expect(target.otp_secret).to be_nil
      expect(target.otp_backup_codes).to be_blank
      expect(target.encrypted_password).to eq(digest)
    end

    it 'offers the button only for an enrolled user, and never on your own page' do
      get user_path(target)
      expect(response.body).not_to include(user_reset_two_factor_path(target))

      enroll.call(target)
      get user_path(target)
      expect(response.body).to include(user_reset_two_factor_path(target))

      enroll.call(admin)
      get user_path(admin)
      expect(response.body).not_to include(user_reset_two_factor_path(admin))
    end

    it 'sends an admin to their own settings page rather than resetting themselves' do
      enroll.call(admin)
      patch user_reset_two_factor_path(admin)
      expect(response.location).to include(two_factor_settings_path)
      expect(admin.reload.two_factor_enabled?).to be(true)
    end

    it 'refuses a case worker' do
      enroll.call(target)
      other = create(:user, roles: 'case worker')
      sign_out admin
      sign_in other
      patch user_reset_two_factor_path(target)
      expect(target.reload.two_factor_enabled?).to be(true)
    end
  end
end
