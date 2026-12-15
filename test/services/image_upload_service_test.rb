require 'test_helper'

class ImageUploadServiceTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @character = characters(:one)
    @character.update!(user: @user)
    @user.update!(upload_bandwidth_kb: 500)
  end

  test "stores the image, charges the quota and defaults to public" do
    result = ImageUploadService.upload(user: @user, content: @character, file: png_upload)

    assert result.success?, result.error
    assert result.image.persisted?
    assert_equal 'Character', result.image.content_type
    assert_equal @character.id, result.image.content_id
    assert_equal @user, result.image.user
    assert_equal 'public', result.image.privacy
    assert_equal 500 - (png_upload.size / 1000.0).ceil, @user.reload.upload_bandwidth_kb
  end

  test "honours a private privacy setting and ignores unknown values" do
    private_result = ImageUploadService.upload(user: @user, content: @character, file: png_upload, privacy: 'private')
    assert_equal 'private', private_result.image.privacy

    odd_result = ImageUploadService.upload(user: @user, content: @character, file: png_upload, privacy: 'friends')
    assert_equal 'public', odd_result.image.privacy
  end

  test "refuses uploads that exceed the remaining quota without charging" do
    @user.update!(upload_bandwidth_kb: 0)

    result = ImageUploadService.upload(user: @user, content: @character, file: png_upload)

    assert_not result.success?
    assert_match(/upload bandwidth/, result.error)
    assert_equal 0, @user.reload.upload_bandwidth_kb
  end

  test "refuses the upload when another request spent the bandwidth first" do
    stale_user = User.find(@user.id)
    @user.update!(upload_bandwidth_kb: 0)

    result = ImageUploadService.upload(user: stale_user, content: @character, file: png_upload)

    assert_not result.success?
    assert_match(/gallery_test\.png couldn't be uploaded because you don't have enough upload bandwidth left\. Upgrade/, result.error)
    assert_equal 0, @user.reload.upload_bandwidth_kb
    assert_equal 0, stale_user.upload_bandwidth_kb
  end

  test "refunds the quota when the file is rejected" do
    result = ImageUploadService.upload(user: @user, content: @character, file: text_upload)

    assert_not result.success?
    assert_match(/not_an_image\.txt/, result.error)
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "converts HEIC uploads to JPEG before storing them" do
    # The local ImageMagick can read but not write HEIC, so a PNG posing as
    # HEIC exercises the conversion path.
    heic = Rack::Test::UploadedFile.new(Rails.root.join('test/fixtures/files/gallery_test.png'), 'image/heic', false, original_filename: 'IMG_0001.HEIC')

    result = ImageUploadService.upload(user: @user, content: @character, file: heic)

    assert result.success?, result.error
    assert_equal 'image/jpeg', result.image.src_content_type
    assert_equal 'JPEG', `identify -format %m #{result.image.src.path(:original)}`.strip
  ensure
    result&.image&.destroy
  end

  test "fails cleanly when no file is given" do
    result = ImageUploadService.upload(user: @user, content: @character, file: nil)

    assert_not result.success?
    assert_equal 'No file was sent.', result.error
  end

  private

  def png_upload
    Rack::Test::UploadedFile.new(Rails.root.join('test/fixtures/files/gallery_test.png'), 'image/png')
  end

  def text_upload
    Rack::Test::UploadedFile.new(Rails.root.join('test/fixtures/files/not_an_image.txt'), 'text/plain')
  end
end
