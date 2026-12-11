require 'test_helper'

class NotebookFullExportTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  setup do
    @user = users(:one)
    sign_in @user
  end

  test "the export page offers a full export" do
    get notebook_export_path

    assert_response :success
    assert_select '#full-notebook-export form[action=?]', notebook_full_export_path
  end

  test "starting an export queues one job and replaces the previous export" do
    old = @user.notebook_exports.create!(status: 'ready', finished_at: 1.day.ago)

    assert_enqueued_with(job: NotebookExportJob) do
      post notebook_full_export_path, params: { include_images: '0' }
    end

    assert_redirected_to notebook_export_path
    assert_not NotebookExport.exists?(old.id)
    assert_equal 1, @user.notebook_exports.count
    export = @user.notebook_exports.first
    assert_equal 'queued', export.status
    assert_equal false, export.include_images
  end

  test "a running export isn't started twice" do
    @user.notebook_exports.create!(status: 'running')

    assert_no_enqueued_jobs(only: NotebookExportJob) do
      post notebook_full_export_path
    end
    assert_equal 1, @user.notebook_exports.count
  end

  test "the page shows progress while an export is being prepared" do
    @user.notebook_exports.create!(status: 'running')

    get notebook_export_path

    assert_select '#full-notebook-export', text: /Preparing your export/
  end

  test "downloading a ready export redirects to the file" do
    export = @user.notebook_exports.create!(status: 'ready', finished_at: Time.current)
    export.archive.attach(io: StringIO.new('zip'), filename: 'x.zip', content_type: 'application/zip')

    get notebook_export_path
    assert_select 'a[href=?]', notebook_full_export_download_path

    get notebook_full_export_download_path
    assert_response :redirect
    assert_match %r{/rails/active_storage/blobs/}, response.location
  end

  test "an expired or missing export can't be downloaded" do
    @user.notebook_exports.create!(status: 'ready', finished_at: 8.days.ago)

    get notebook_full_export_download_path

    assert_redirected_to notebook_export_path
  end

  test "another user's export is never offered" do
    other = users(:two).notebook_exports.create!(status: 'ready', finished_at: Time.current)
    other.archive.attach(io: StringIO.new('zip'), filename: 'x.zip', content_type: 'application/zip')

    get notebook_full_export_download_path

    assert_redirected_to notebook_export_path
  end
end
