require 'test_helper'

class AppLinksControllerTest < ActionDispatch::IntegrationTest
  test 'names the Android app and its EAS signing fingerprint' do
    get '/.well-known/assetlinks.json'
    assert_response :success
    statement = JSON.parse(response.body).first
    assert_equal ['delegate_permission/common.handle_all_urls'], statement['relation']
    assert_equal 'com.indentlabs.notebook', statement['target']['package_name']
    assert_equal [AppLinksController::EAS_SIGNING_FINGERPRINT], statement['target']['sha256_cert_fingerprints']
  end

  test 'adds fingerprints from the environment' do
    ENV['ANDROID_APP_CERT_FINGERPRINTS'] = 'aa:bb:cc, DD:EE:FF'
    get '/.well-known/assetlinks.json'
    fingerprints = JSON.parse(response.body).first['target']['sha256_cert_fingerprints']
    assert_equal [AppLinksController::EAS_SIGNING_FINGERPRINT, 'AA:BB:CC', 'DD:EE:FF'], fingerprints
  ensure
    ENV.delete('ANDROID_APP_CERT_FINGERPRINTS')
  end
end
