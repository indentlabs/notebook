# Lets the Notebook.ai mobile app open notebook.ai links (universe invites) when it's installed.
#
#   /.well-known/assetlinks.json   Android App Links: the app's package and signing certificates
#
# The fingerprint of the app's EAS signing key is built in (it's public: anyone can read it from
# the app). Add others, such as Google Play's app signing key once the app is in the store, with
# ANDROID_APP_CERT_FINGERPRINTS (comma separated, as Expo's or Play's credentials pages show them).
class AppLinksController < ActionController::API
  ANDROID_PACKAGE = 'com.indentlabs.notebook'.freeze
  EAS_SIGNING_FINGERPRINT = '18:1A:E6:31:35:0E:0F:FB:2B:9B:05:8B:96:FD:75:5E:E8:28:31:06:A8:6B:3F:8A:E4:80:00:BD:C2:E8:A5:86'.freeze

  def self.android_fingerprints
    extra = ENV['ANDROID_APP_CERT_FINGERPRINTS'].to_s.split(',').map { |f| f.strip.upcase }.reject(&:blank?)
    ([EAS_SIGNING_FINGERPRINT] + extra).uniq
  end

  def android
    statements = [{
      relation: ['delegate_permission/common.handle_all_urls'],
      target:   {
        namespace:                'android_app',
        package_name:             ENV['ANDROID_APP_PACKAGE'].presence || ANDROID_PACKAGE,
        sha256_cert_fingerprints: self.class.android_fingerprints
      }
    }]

    expires_in 1.hour, public: true
    render json: statements
  end
end
