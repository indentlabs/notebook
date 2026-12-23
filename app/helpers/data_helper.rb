module DataHelper
  def review_tone(type)
    "--c: #{type.hex_color}; --wash: #{type.hex_color}15"
  end

  def review_icon(type)
    tag.i(type.icon, class: 'material-icons', aria: { hidden: true })
  end

  def review_note(page, caption)
    type = page.class
    link_to page, class: 'note', style: review_tone(type) do
      safe_join([
        tag.span(safe_join([review_icon(type), type.model_name.human]), class: 'label'),
        tag.h3(page.try(:name).presence || page.try(:title).presence || 'Untitled'),
        tag.small(caption)
      ])
    end
  end

  def review_photo(photo)
    page = photo.content
    link_to page, class: 'snapshot', style: review_tone(page.class) do
      safe_join([
        image_tag(photo.src.url(:large), alt: photo.notes.to_s, loading: 'lazy',
                  style: "object-position: #{photo.object_position_css}"),
        tag.span(safe_join([review_icon(page.class), page.name.presence || 'Untitled']), class: 'label')
      ])
    end
  end
end
