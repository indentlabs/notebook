require 'test_helper'

# Upload bandwidth is charged when an image is stored and credited when it is
# deleted, by ImageUpload itself, whichever code path creates or deletes it.
class ImageUploadBandwidthTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @character = characters(:one)
    @character.update!(user: @user)
    @user.update!(upload_bandwidth_kb: 500)
  end

  test "storing an image charges its size in whole kilobytes" do
    image = create_image

    assert image.persisted?
    assert_equal 1, image.bandwidth_kb
    assert_equal 499, @user.reload.upload_bandwidth_kb
  end

  test "deleting an image credits back exactly what it was charged" do
    image = create_image
    image.destroy!

    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "uploading and deleting repeatedly never raises the allowance" do
    3.times { create_image.destroy! }

    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "images added through a page's nested image fields are charged too" do
    assert_difference -> { @character.image_uploads.count }, 1 do
      @character.update!(image_uploads_attributes: [{ src: png_upload }])
    end
    assert_equal 499, @user.reload.upload_bandwidth_kb

    @character.image_uploads.last.destroy!
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "an image is not stored when its uploader lacks the bandwidth" do
    @user.update!(upload_bandwidth_kb: 0)

    image = create_image

    assert_not image.persisted?
    assert_match(/upload bandwidth/, image.errors[:src].first)
    assert_equal 0, @user.reload.upload_bandwidth_kb
  end

  test "the charge is undone when storing the file fails" do
    image = ImageUpload.new(user: @user, content: @character, src: png_upload)
    image.define_singleton_method(:delete_s3_image) { nil }
    image.src.define_singleton_method(:flush_writes) { raise IOError, 'storage unavailable' }

    assert_raises(IOError) { image.save }
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "files over the size limit are refused without charging" do
    image = ImageUpload.new(user: @user, content: @character, src: png_upload)
    image.src_file_size = ImageUpload::MAX_FILE_SIZE_BYTES

    assert_not image.save
    assert_match(/too large/, image.errors[:src].join)
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "images without a stored file neither charge nor credit" do
    image = ImageUpload.create!(user: @user, content: @character)
    assert_equal 500, @user.reload.upload_bandwidth_kb

    image.destroy!
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "the page owner pays when an image has no uploader recorded" do
    image = create_image
    image.update_columns(user_id: nil)

    image.reload.destroy!
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  private

  def create_image
    ImageUpload.create(user: @user, content: @character, src: png_upload)
  end

  def png_upload
    Rack::Test::UploadedFile.new(Rails.root.join('test/fixtures/files/gallery_test.png'), 'image/png')
  end
end
