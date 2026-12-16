# JSON endpoints behind the Wordsmith panel in the document editor. Lookups are
# answered entirely from the local wordsmith_entries table (see Wordsmith::Lookup).
class WordsmithController < ApplicationController
  before_action :authenticate_user!

  def lookup
    unless Wordsmith::Lookup.available?
      return render json: { available: false }
    end

    # Reference data only changes when the dictionary is re-imported.
    expires_in 1.day

    render json: Wordsmith::Lookup.new(params[:q]).call.merge(available: true)
  end

  # Adds a word to the writer's own "Words to watch" list.
  def watch
    watch_word = current_user.wordsmith_watch_words.find_or_initialize_by(word: WordsmithWatchWord.normalize(params[:word]))

    if watch_word.persisted? || watch_word.save
      render json: { words: watched_words }
    else
      render json: { error: watch_word.errors.full_messages.to_sentence }, status: :unprocessable_entity
    end
  end

  def unwatch
    current_user.wordsmith_watch_words.where(word: WordsmithWatchWord.normalize(params[:word])).delete_all

    render json: { words: watched_words }
  end

  private

  def watched_words
    current_user.wordsmith_watch_words.order(:word).pluck(:word)
  end
end
