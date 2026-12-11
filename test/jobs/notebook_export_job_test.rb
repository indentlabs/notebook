require 'test_helper'
require 'minitest/mock'

class NotebookExportJobTest < ActiveJob::TestCase
  setup do
    @user = users(:one)
  end

  test "builds the zip, marks the export ready and notifies the user" do
    export = @user.notebook_exports.create!(include_images: false)

    assert_difference -> { @user.notifications.count }, 1 do
      NotebookExportJob.perform_now(export.id)
    end

    export.reload
    assert_equal 'ready', export.status
    assert export.ready?
    assert export.archive.attached?
    assert_equal 'application/zip', export.archive.content_type
    assert export.counts.key?('documents')
    assert_equal 'notebook-export-ready', @user.notifications.order(:id).last.reference_code
  end

  test "records a failure" do
    export = @user.notebook_exports.create!

    failing = Object.new
    def failing.write_to(_path) = raise(IOError, 'disk full')
    NotebookExportService.stub(:new, failing) do
      assert_raises(IOError) { NotebookExportJob.perform_now(export.id) }
    end

    export.reload
    assert_equal 'failed', export.status
    assert_match 'disk full', export.error_message
  end

  test "ignores exports that already ran" do
    export = @user.notebook_exports.create!(status: 'ready')

    assert_no_difference -> { @user.notifications.count } do
      NotebookExportJob.perform_now(export.id)
    end
  end
end
