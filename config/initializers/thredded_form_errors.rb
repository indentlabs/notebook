# Thredded 1.x (through 1.2.1) copies a child record's errors onto its form with
# `errors.each { |attribute, message| ... }`. Since Rails 7.0, Errors#each
# yields ActiveModel::Error objects instead, so an invalid new topic, private
# message or preferences form raised NoMethodError instead of showing the
# error. Thredded fixed this in 2.0, which needs Rails 8; delete this file once
# we're on Thredded 2.
module ThreddedFormErrors
  module Promote
    def promote_errors(child_errors, prefix = nil)
      child_errors.each do |error|
        errors.add([prefix, error.attribute].compact.join('_'), error.message)
      end
    end
  end

  # TopicForm and PrivateTopicForm call promote_errors(errors) with no prefix
  module PromoteWithoutPrefix
    def promote_errors(child_errors)
      child_errors.each do |error|
        errors.add(error.attribute, error.message)
      end
    end
  end
end

Rails.application.config.to_prepare do
  Thredded::TopicForm.prepend(ThreddedFormErrors::PromoteWithoutPrefix)
  Thredded::PrivateTopicForm.prepend(ThreddedFormErrors::PromoteWithoutPrefix)
  Thredded::UserPreferencesForm.prepend(ThreddedFormErrors::Promote)
end
