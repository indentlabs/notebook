# Lets the Notebook.ai mobile app open notebook.ai links (universe invites) when it's installed.
#
#   /.well-known/assetlinks.json   Android App Links: the app's package and signing certificates
#
# Set ANDROID_APP_CERT_FINGERPRINTS to the SHA-256 fingerprints of the app's signing keys
# (comma separated, as Expo's credentials page shows them). Without it the list is empty and
# links keep opening the website.
class AppLinksController < ActionController::API
  ANDROID_PACKAGE = 'com.indentlabs.notebook'.freeze

  def self.android_fingerprints
    ENV['ANDROID_APP_CERT_FINGERPRINTS'].to_s.split(',').map { |f| f.strip.upcase }.reject(&:blank?)
  end

  def android
    fingerprints = self.class.android_fingerprints
    statements = fingerprints.empty? ? [] : [{
      relation: ['delegate_permission/common.handle_all_urls'],
      target:   {
        namespace:                'android_app',
        package_name:             ENV['ANDROID_APP_PACKAGE'].presence || ANDROID_PACKAGE,
        sha256_cert_fingerprints: fingerprints
      }
    }]

    expires_in 1.hour, public: true
    render json: statements
  end
end
