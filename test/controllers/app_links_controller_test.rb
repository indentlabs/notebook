require 'test_helper'

class AppLinksControllerTest < ActionDispatch::IntegrationTest
  test 'lists no apps until the signing fingerprint is set' do
    get '/.well-known/assetlinks.json'
    assert_response :success
    assert_equal [], JSON.parse(response.body)
  end

  test 'names the Android app and its signing fingerprints' do
    ENV['ANDROID_APP_CERT_FINGERPRINTS'] = 'aa:bb:cc, DD:EE:FF'
    get '/.well-known/assetlinks.json'
    statement = JSON.parse(response.body).first
    assert_equal ['delegate_permission/common.handle_all_urls'], statement['relation']
    assert_equal 'com.indentlabs.notebook', statement['target']['package_name']
    assert_equal ['AA:BB:CC', 'DD:EE:FF'], statement['target']['sha256_cert_fingerprints']
  ensure
    ENV.delete('ANDROID_APP_CERT_FINGERPRINTS')
  end
end
