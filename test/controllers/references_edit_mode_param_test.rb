require 'test_helper'

# The references page can open in edit mode from a link (?editing=true). Only the
# literal values true/false should ever reach the page's Alpine state.
class ReferencesEditModeParamTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner  = users(:one)
    @viewer = users(:two)
    @page   = Character.create!(user: @owner, name: 'Shared character', privacy: 'public')
  end

  def edit_mode_state
    response.body[/x-data="\{ showEditMode: ([^"]*) \}"/, 1]
  end

  test "edit mode starts off by default" do
    sign_in @viewer
    get references_character_path(@page)

    assert_response :success
    assert_equal 'false', edit_mode_state
  end

  test "editing=true opens edit mode" do
    sign_in @owner
    get references_character_path(@page, editing: 'true')

    assert_response :success
    assert_equal 'true', edit_mode_state
  end

  test "any other editing value leaves edit mode off and is not copied into the page" do
    sign_in @viewer
    ['alert(1)', 'false', '1', "true; alert(1)"].each do |value|
      get references_character_path(@page, editing: value)

      assert_response :success
      assert_equal 'false', edit_mode_state, "editing=#{value.inspect}"
      assert_not_includes response.body, 'alert(1)'
    end
  end

  test "an array editing value leaves edit mode off" do
    sign_in @viewer
    get references_character_path(@page), params: { editing: ['true'] }

    assert_response :success
    assert_equal 'false', edit_mode_state
  end
end
