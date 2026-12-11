# Builds a NotebookExport's zip in the background and tells the user when it's
# ready. See NotebookExportService and docs/notebook_export_format.md.
class NotebookExportJob < ApplicationJob
  queue_as :export

  def perform(export_id)
    export = NotebookExport.find_by(id: export_id)
    return if export.nil? || export.status != 'queued'

    export.update!(status: 'running', started_at: Time.current)
    last_touch = Time.current
    service = NotebookExportService.new(
      export.user,
      include_images: export.include_images,
      # Keep updated_at fresh so a live export isn't mistaken for a dead one.
      progress: lambda do |_counts|
        next if Time.current - last_touch < 60

        last_touch = Time.current
        export.touch
      end
    )

    Tempfile.create(['notebook-export', '.zip'], binmode: true) do |file|
      file.close
      counts = service.write_to(file.path)
      export.archive.attach(
        io:           File.open(file.path, 'rb'),
        filename:     export.filename,
        content_type: 'application/zip'
      )
      export.update!(status: 'ready', counts: counts, finished_at: Time.current)
    end

    notify(export)
  rescue StandardError => e
    export&.update_columns(status: 'failed', error_message: "#{e.class}: #{e.message}".first(1000), finished_at: Time.current)
    raise
  end

  private

  def notify(export)
    export.user.notifications.create(
      message_html:     "<div>Your notebook export is ready to download.</div>",
      icon:             'file_download',
      icon_color:       'green',
      happened_at:      DateTime.current,
      passthrough_link: Rails.application.routes.url_helpers.notebook_export_path,
      reference_code:   'notebook-export-ready'
    )
  end
end
