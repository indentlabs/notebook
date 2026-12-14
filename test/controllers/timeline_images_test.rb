require 'test_helper'

# Adding images to a timeline and seeing them where a timeline is shown:
# the editor's banner and Images window, the no-JavaScript gallery page
# and upload, and the cover on the timeline page and its link previews.
class TimelineImagesTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  XHR = { 'X-Requested-With' => 'XMLHttpRequest' }.freeze

  setup do
    @owner    = users(:one)
    @stranger = users(:two)
    @timeline = Timeline.create!(name: 'Red Thread', user: @owner, privacy: 'public')
  end

  def add_image(privacy: 'public')
    result = ImageUploadService.upload(user: @owner, content: @timeline,
                                       file: fixture_file_upload('gallery_test.png', 'image/png'),
                                       privacy: privacy)
    assert result.success?, result.error
    result.image
  end

  test "the editor prompts for a cover image and loads the gallery only when asked" do
    sign_in @owner
    get edit_timeline_path(@timeline)
    assert_response :success

    assert_select "[data-timeline-cover-control] [data-open-gallery][href='#{gallery_timeline_path(@timeline)}']", text: /Add cover image/
    assert_select "img[alt='Red Thread banner image'][src*='card-headers/timelines']"
    assert_equal 2, response.body.scan('@click.prevent="openGallery()"').size
    assert_select "[data-timeline-cover-control]", count: 2 do |controls|
      controls.each do |control|
        assert_match(/Timeline Actions/, control.next_element.text)
        assert control.ancestors.any? { |ancestor| ancestor['x-show'] == "activeRightPanel === 'settings'" }
        assert_not_includes control.at_css('span')['class'].to_s, 'sr-only'
      end
    end
    assert_select "[x-ref=coverSlot] [data-open-gallery]", count: 0
    assert_select "[data-gallery-url='#{gallery_timeline_path(@timeline)}']"
    assert_select "[data-controller~=gallery]", count: 0
  end

  test "the editor shows the cover image once there is one" do
    add_image
    sign_in @owner
    get edit_timeline_path(@timeline)

    assert_select "[data-open-gallery]", text: /Edit images/
    assert_select "img[alt='Red Thread banner image']:not([src*='card-headers'])"
  end

  test "the Images window gets the timeline's gallery without the page around it" do
    add_image
    sign_in @owner
    get gallery_timeline_path(@timeline), headers: XHR

    assert_response :success
    assert_no_match(/<html/i, response.body)
    assert_select "[data-controller~=gallery][data-gallery-content-type-value=Timeline][data-gallery-content-id-value='#{@timeline.id}']"
    assert_select "[data-controller~=gallery] .gallery-card", 1
  end

  test "without JavaScript the gallery is a page of its own" do
    sign_in @owner
    get gallery_timeline_path(@timeline)

    assert_response :success
    assert_select "html"
    assert_select "a[href='#{edit_timeline_path(@timeline)}']"
    assert_select "[data-controller~=gallery]"
  end

  test "the cover slot can be re-rendered on its own" do
    sign_in @owner
    get cover_timeline_path(@timeline), headers: XHR
    assert_response :success
    assert_select '[data-timeline-has-cover=false]'
    assert_select '[data-open-gallery]', count: 0

    add_image
    get cover_timeline_path(@timeline), headers: XHR
    assert_select '[data-timeline-has-cover=true]'
    assert_select '[data-open-gallery]', count: 0

    @timeline.image_uploads.destroy_all
    get cover_timeline_path(@timeline), headers: XHR
    assert_select '[data-timeline-has-cover=false]'
  end

  test "the no-JavaScript upload form saves images and charges upload bandwidth" do
    sign_in @owner
    bandwidth_before = @owner.reload.upload_bandwidth_kb

    assert_difference -> { @timeline.image_uploads.count }, 1 do
      patch timeline_path(@timeline), params: {
        timeline: { image_uploads_attributes: { '0' => { src: fixture_file_upload('gallery_test.png', 'image/png') } } }
      }
    end

    assert_redirected_to gallery_timeline_path(@timeline)
    assert_operator @owner.reload.upload_bandwidth_kb, :<, bandwidth_before
  end

  test "the editor's own saves still get JSON back" do
    sign_in @owner
    patch timeline_path(@timeline), params: { timeline: { name: 'Renamed' } }, as: :json

    assert_response :success
    assert_equal 'Renamed', @timeline.reload.name
  end

  test "people who can't edit the timeline can't reach its gallery or upload to it" do
    sign_in @stranger

    get gallery_timeline_path(@timeline), headers: XHR
    assert_redirected_to root_path
    get cover_timeline_path(@timeline), headers: XHR
    assert_redirected_to root_path

    assert_no_difference -> { ImageUpload.count } do
      patch timeline_path(@timeline), params: {
        timeline: { image_uploads_attributes: { '0' => { src: fixture_file_upload('gallery_test.png', 'image/png') } } }
      }
    end
  end

  test "the timeline page shows the cover and uses it for link previews" do
    add_image
    get timeline_path(@timeline)

    assert_response :success
    assert_select "img[alt='Red Thread banner image']:not([src*='card-headers'])"
    assert_select "meta[property='og:image']" do |tags|
      assert tags.none? { |tag| tag['content'].include?('card-headers/') }, 'og:image should be the uploaded cover'
    end
  end

  test "without a cover the timeline page shows the stock banner, and visitors don't see private images" do
    stock_banner = "img[alt='Red Thread banner image'][src*='card-headers/timelines']"

    get timeline_path(@timeline)
    assert_select stock_banner

    add_image(privacy: 'private')
    get timeline_path(@timeline)
    assert_select stock_banner

    sign_in @owner
    get timeline_path(@timeline)
    assert_select "img[alt='Red Thread banner image']:not([src*='card-headers'])"
  end
end
