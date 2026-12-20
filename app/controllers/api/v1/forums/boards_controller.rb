module Api
  module V1
    module Forums
      #   GET /api/v1/forum/boards   board groups and boards, as on the forum's front page
      class BoardsController < BaseController
        def index
          groups = Thredded::MessageboardGroupView.grouped(
            Thredded::MessageboardPolicy::Scope.new(forum_user, Thredded::Messageboard.all).resolve,
            user: forum_user
          )

          render json: { groups: presenter.groups(groups) }
        end
      end
    end
  end
end
