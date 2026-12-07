# frozen_string_literal: true
require 'rails_helper'

# 2026-12: staff looking for their organization's site landed on the demo and could not sign in.
# A demo / training install sets TRAINING_SITE in .env and the sign-in page says what it is.
RSpec.describe 'Training-site banner on the sign-in page', type: :request do
  def with_env(value)
    original = ENV['TRAINING_SITE']
    value.nil? ? ENV.delete('TRAINING_SITE') : ENV['TRAINING_SITE'] = value
    yield
  ensure
    original.nil? ? ENV.delete('TRAINING_SITE') : ENV['TRAINING_SITE'] = original
  end

  it 'is absent by default' do
    with_env(nil) do
      get new_user_session_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('training-site-banner')
    end
  end

  %w[true 1 YES on].each do |value|
    it "is shown when TRAINING_SITE=#{value}" do
      with_env(value) do
        get new_user_session_path
        expect(response.body).to include('training-site-banner')
        expect(response.body).to include('practice data only')
      end
    end
  end

  ['false', '0', '', 'no'].each do |value|
    it "stays hidden when TRAINING_SITE=#{value.inspect}" do
      with_env(value) do
        get new_user_session_path
        expect(response.body).not_to include('training-site-banner')
      end
    end
  end
end
