require 'test_helper'

class PageCollectionCreationAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @free_user = users(:one)
    @free_user.update_column(:selected_billing_plan_id, nil)

    @premium_user = users(:two)
    @premium_user.update_column(:selected_billing_plan_id, BillingPlan::PREMIUM_IDS.first)
  end

  def collection_params(title)
    { page_collection: { title: title, privacy: 'private' } }
  end

  test "free accounts are sent to the subscription page from the new collection form" do
    sign_in @free_user

    get new_page_collection_path

    assert_redirected_to subscription_path
  end

  test "free accounts can't create a collection by submitting the form" do
    sign_in @free_user

    assert_no_difference -> { PageCollection.count } do
      post page_collections_path, params: collection_params('Free collection')
    end

    assert_redirected_to subscription_path
  end

  test "Premium accounts can open the form and create a collection" do
    sign_in @premium_user

    get new_page_collection_path
    assert_response :success

    assert_difference -> { PageCollection.where(user_id: @premium_user.id).count }, 1 do
      post page_collections_path, params: collection_params('Premium collection')
    end

    assert_redirected_to page_collection_path(PageCollection.where(user_id: @premium_user.id).last)
  end

  test "signed out visitors are asked to sign in" do
    post page_collections_path, params: collection_params('Anonymous collection')

    assert_redirected_to new_user_session_path
  end
end
