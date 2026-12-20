module Api
  module V1
    module Forums
      # People on the forums (docs/forum_api.md, "People").
      #
      #   GET    /api/v1/forum/users?q=          find people by username, for @-mentions and new messages
      #   POST   /api/v1/forum/users/:id/block   block someone: their posts and messages are hidden
      #   DELETE /api/v1/forum/users/:id/block   stop blocking them
      #   GET    /api/v1/forum/blocked           the people this person blocks
      class UsersController < BaseController
        before_action :require_signed_in!, except: %i[index]

        def index
          query = params[:q].to_s.strip.delete_prefix('@')
          return render json: { users: [] } if query.length < 2

          like  = "#{ActiveRecord::Base.sanitize_sql_like(query.downcase)}%"
          users = User.where('LOWER(username) LIKE ?', like).where.not(username: [nil, ''])
          users = users.where.not(id: @current_api_user.id) if signed_in?
          users = users.order(Arel.sql('LENGTH(username)'), :username).limit(10)

          render json: { users: users.map { |user| presenter.author(user) } }
        end

        def block
          user = User.find(params[:id])
          return render_api_error(:unprocessable_entity, 'own_account', "You can't block yourself.") if user.id == @current_api_user.id

          UserBlocking.find_or_create_by!(user_id: @current_api_user.id, blocked_user_id: user.id)
          render json: { blocked: true }
        end

        def unblock
          UserBlocking.where(user_id: @current_api_user.id, blocked_user_id: params[:id].to_i).destroy_all
          render json: { blocked: false }
        end

        def blocked
          render json: { users: @current_api_user.blocked_users.order(:username).map { |user| presenter.author(user) } }
        end
      end
    end
  end
end
