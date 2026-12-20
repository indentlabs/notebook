require 'test_helper'

class SerendipitousServiceTest < ActiveSupport::TestCase
  setup do
    @user     = users(:one)
    @category = AttributeCategory.create!(user: @user, name: 'questions', label: 'Questions', entity_type: 'character')
    @field    = AttributeField.create!(user: @user, attribute_category: @category, label: 'Eye color',
      name: 'eye_color_q', field_type: 'text_area')
  end

  def character(name)
    Character.create!(user: @user, name: name)
  end

  # Fills in every visible text field of the user's character template for the page.
  def fill_in(page)
    AttributeField.where(user: @user, field_type: 'text_area', hidden: [nil, false],
                         attribute_category_id: AttributeCategory.where(user: @user, entity_type: 'character').select(:id))
                  .find_each do |field|
      Attribute.create!(user: @user, attribute_field: field, entity: page, value: 'filled')
    end
  end

  test "question text finds the site's question for multi-word labels" do
    mira = character('Mira')

    assert_equal 'What is Mira’s eye color?', SerendipitousService.question_text(mira, @field)
  end

  test "question text keeps punctuation in keys, as the page editor's placeholders do" do
    mira  = character('Mira')
    field = AttributeField.new(label: 'Condition(s)')

    assert_equal I18n.t('serendipitous_questions.attributes.character.condition(s)', name: 'Mira'),
                 SerendipitousService.question_text(mira, field)
  end

  test "question text falls back to a question built from the label" do
    mira  = character('Mira')
    field = AttributeField.new(label: 'Secret Wish')

    assert_equal "What is Mira's secret wish?", SerendipitousService.question_text(mira, field)
  end

  test "question_from skips pages that are filled in" do
    full = character('Full')
    fill_in(full)
    open = character('Open')

    page, field = SerendipitousService.question_from([full, open])

    assert_equal open, page
    assert_equal 'text_area', field.field_type
  end

  test "question_from returns nothing when every page is filled in" do
    full = character('Full')
    fill_in(full)

    assert_equal [nil, nil], SerendipitousService.question_from([full])
    assert_equal [nil, nil], SerendipitousService.question_from([])
  end
end
