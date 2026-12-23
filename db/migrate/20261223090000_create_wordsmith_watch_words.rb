# A writer's own additions to Wordsmith's "Words to watch" check in the document
# editor: words and phrases they want pointed out in their writing.
class CreateWordsmithWatchWords < ActiveRecord::Migration[6.1]
  def change
    create_table :wordsmith_watch_words do |t|
      t.references :user, null: false, index: false
      t.string :word, null: false
      t.datetime :created_at, null: false
    end

    add_index :wordsmith_watch_words, [:user_id, :word], unique: true
  end
end
