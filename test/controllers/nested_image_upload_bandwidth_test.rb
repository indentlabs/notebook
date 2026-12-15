require 'test_helper'

# The gallery's no-JavaScript form posts files as nested image fields on the
# page's own form. Those files must be stored (and charged) like any other
# upload, and deleting them must give back only what was charged.
class NestedImageUploadBandwidthTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = users(:one)
    @user.update!(upload_bandwidth_kb: 500)
    @character = characters(:one)
    @character.update!(user: @user)
    sign_in @user
  end

  test "a page's nested image upload is charged and deleting it restores the original balance" do
    assert_difference -> { @character.image_uploads.count }, 1 do
      patch character_path(@character), params: {
        character: { image_uploads_attributes: { '0' => { src: fixture_file_upload('gallery_test.png', 'image/png') } } }
      }
    end
    assert_equal 499, @user.reload.upload_bandwidth_kb

    image = @character.image_uploads.order(:id).last
    delete image_deletion_path(image), headers: { 'Accept' => 'application/json' }

    body = JSON.parse(response.body)
    assert_equal true, body['success']
    assert_equal 1, body['reclaimed_kb']
    assert_equal 500, body['remaining_kb']
    assert_equal 500, @user.reload.upload_bandwidth_kb
  end

  test "a page's nested image upload is refused when the bandwidth has run out" do
    @user.update!(upload_bandwidth_kb: 0)

    assert_no_difference -> { ImageUpload.count } do
      patch character_path(@character), params: {
        character: { image_uploads_attributes: { '0' => { src: fixture_file_upload('gallery_test.png', 'image/png') } } }
      }
    end
    assert_match(/upload bandwidth/, flash[:alert])
    assert_equal 0, @user.reload.upload_bandwidth_kb
  end

  test "nested fields can't change or remove existing images" do
    image = ImageUploadService.upload(user: @user, content: @character,
                                      file: fixture_file_upload('gallery_test.png', 'image/png')).image

    patch character_path(@character), params: {
      character: { image_uploads_attributes: { '0' => { id: image.id, privacy: 'private', _destroy: '1' } } }
    }

    assert ImageUpload.exists?(image.id)
    assert_equal 'public', image.reload.privacy
    assert_equal 499, @user.reload.upload_bandwidth_kb
  end

  test "a book's nested image upload is charged" do
    book = Book.create!(name: 'Album', user: @user)

    assert_difference -> { book.image_uploads.count }, 1 do
      patch book_path(book), params: {
        book: { image_uploads_attributes: { '0' => { src: fixture_file_upload('gallery_test.png', 'image/png') } } }
      }
    end

    assert_redirected_to edit_book_path(book)
    assert_equal 499, @user.reload.upload_bandwidth_kb
  end
end
