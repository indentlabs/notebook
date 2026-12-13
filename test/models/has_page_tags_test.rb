require 'test_helper'

class HasPageTagsTest < ActiveSupport::TestCase
  setup do
    @user     = users(:one)
    @timeline = Timeline.create!(name: "Tagged", user: @user)
  end

  def tags
    @timeline.page_tags.reload.order(:tag).pluck(:tag)
  end

  test "update_tags adds tags with slugs, owned by the page's owner" do
    @timeline.update_tags(["Main plot", "Season"])

    assert_equal ["Main plot", "Season"], tags
    assert_equal %w[main-plot season], @timeline.page_tags.order(:tag).pluck(:slug)
    assert_equal [@user.id], @timeline.page_tags.distinct.pluck(:user_id)
  end

  test "update_tags removes tags that are no longer listed and keeps the rest" do
    @timeline.update_tags(%w[Season Episode])
    kept = @timeline.page_tags.find_by(tag: "Season")

    @timeline.update_tags(%w[Season Finale])

    assert_equal %w[Finale Season], tags
    assert_equal kept, @timeline.page_tags.find_by(tag: "Season")
  end

  test "update_tags takes the delimited string that tag fields submit" do
    @timeline.update_tags(["Season", "Main plot"].join(PageTag::SUBMISSION_DELIMITER))

    assert_equal ["Main plot", "Season"], tags
  end

  test "update_tags ignores blanks and repeats, and an empty list clears every tag" do
    @timeline.update_tags(["Season", "", "Season", nil])
    assert_equal %w[Season], tags

    @timeline.update_tags("")
    assert_empty tags
  end
end
