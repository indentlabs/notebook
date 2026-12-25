module Api
  module V1
    module Community
      # Page collections, as on the website's /collections pages (docs/community_api.md, "Collections").
      #
      #   GET    /api/v1/community/collections                    yours, followed, from people you follow, and others to explore
      #   GET    /api/v1/community/collections/:id                ?type= &contributor= &sort=recent|chronological|alphabetical|shuffle &page=
      #   POST   /api/v1/community/collections                    create one (Premium, as on the website)
      #   PATCH  /api/v1/community/collections/:id                (the owner)
      #   DELETE /api/v1/community/collections/:id                (the owner)
      #   POST   /api/v1/community/collections/:id/follow         get notified when pages are added
      #   DELETE /api/v1/community/collections/:id/follow
      #   POST   /api/v1/community/collections/:id/report
      #   GET    /api/v1/community/collections/:id/submissions    pages waiting for review (the owner)
      #   POST   /api/v1/community/collections/:id/submissions    { page: "Character-12" or "Character-<uuid>", explanation }
      #   POST   /api/v1/community/submissions/:id/approve        (the owner)
      #   POST   /api/v1/community/submissions/:id/pass           turn a submission down (the owner)
      #   DELETE /api/v1/community/submissions/:id                take an accepted page out (the owner)
      #   POST   /api/v1/community/collections/:id/editor_picks   { submission_id }  up to 6 (the owner)
      #   PATCH  /api/v1/community/collections/:id/editor_picks/:submission_id   { position: 1-6 }
      #   DELETE /api/v1/community/collections/:id/editor_picks/:submission_id
      class CollectionsController < BaseController
        PER_PAGE   = 25
        PAGE_TYPES = Rails.application.config.content_types[:all].map(&:name).freeze
        EDITABLE   = %i[title subtitle description color privacy allow_submissions auto_accept].freeze

        before_action :require_signed_in!, except: %i[index show]
        before_action :set_collection, except: %i[index create approve pass destroy_submission]
        before_action :require_readable!, only: %i[show follow unfollow report create_submission]
        before_action :require_owner!, only: %i[update destroy submissions add_pick move_pick remove_pick]
        before_action :set_submission, only: %i[approve pass destroy_submission]

        def index
          explore = PageCollection.where(privacy: 'public')
          unless signed_in?
            return render json: { mine: [], followed: [], network: [], explore: explore.order(updated_at: :desc).limit(24).map { |c| presenter.collection(c) } }
          end

          mine     = @current_api_user.page_collections.order(updated_at: :desc).to_a
          followed = @current_api_user.followed_page_collections.where(privacy: 'public').where.not(user_id: blocked_ids).to_a
          network  = PageCollection.where(user_id: @current_api_user.followed_users.pluck(:id), privacy: 'public')
                                   .where.not(id: followed.map(&:id)).order(updated_at: :desc).to_a
          seen     = (mine + followed + network).map(&:id)
          others   = explore.where.not(id: seen).where.not(user_id: blocked_ids).order(Arel.sql(random_sql)).limit(9)

          pending = PageCollectionSubmission.where(accepted_at: nil, page_collection_id: mine.map(&:id)).group(:page_collection_id).count
          render json: {
            mine:     mine.map { |c| presenter.collection(c).merge(pending_submissions: pending[c.id].to_i) },
            followed: followed.map { |c| presenter.collection(c) },
            network:  network.map { |c| presenter.collection(c) },
            explore:  others.map { |c| presenter.collection(c) }
          }
        end

        def show
          pages = @collection.accepted_submissions.includes(:user, content: %i[universe user])
          pages = pages.where(content_type: params[:type].to_s) if params[:type].present?
          pages = pages.where(user_id: params[:contributor].to_i) if params[:contributor].present?
          pages = sorted(pages)
          visible = pages.to_a.select { |submission| submission.content && presenter.readable?(submission.content) }
          page_rows = visible.drop((page_param - 1) * PER_PAGE).first(PER_PAGE)

          picks = params[:contributor].present? ? [] : @collection.editor_picks_ordered.includes(:user, content: %i[universe user])
          picks = picks.where(content_type: params[:type].to_s) if params[:type].present? && picks.present?
          picks = picks.to_a.select { |submission| submission.content && presenter.readable?(submission.content) }

          contributor_ids = @collection.accepted_submissions.reorder(nil).distinct.pluck(:user_id) - [@collection.user_id]
          render json: {
            collection:   presenter.collection(@collection, details: true),
            editor_picks: picks.map { |submission| presenter.submission(submission) },
            pages:        page_rows.map { |submission| presenter.submission(submission) },
            page:         page_param,
            has_more:     visible.size > page_param * PER_PAGE,
            contributors: User.where(id: contributor_ids).map { |person| presenter.user(person) },
            submittable:  submittable_pages
          }
        end

        def create
          return render_api_error(:forbidden, 'premium_required', 'Creating a Collection requires a Premium subscription.') unless CollectionAuthorizer.creatable_by?(@current_api_user)

          collection = PageCollection.new(collection_params.merge(user: @current_api_user))
          collection.page_types = page_types_param if params.key?(:page_types)
          collection.header_image.attach(params[:header_image]) if params[:header_image].respond_to?(:read)
          return render_api_error(:unprocessable_entity, 'invalid', collection.errors.full_messages.to_sentence) unless collection.save

          # A new public collection goes in the creator's followers' Streams, as on the website
          if collection.privacy == 'public'
            ContentPageShare.create(user_id: @current_api_user.id, content_page_type: PageCollection.name, content_page_id: collection.id,
                                    shared_at: collection.created_at, privacy: 'public', message: 'I created a new Collection!')
          end
          render json: { collection: presenter.collection(collection.reload, details: true) }, status: :created
        end

        def update
          @collection.assign_attributes(collection_params)
          @collection.page_types = page_types_param if params.key?(:page_types)
          @collection.header_image.attach(params[:header_image]) if params[:header_image].respond_to?(:read)
          @collection.header_image.purge if ActiveModel::Type::Boolean.new.cast(params[:remove_header_image]) && @collection.header_image.attached?
          return render_api_error(:unprocessable_entity, 'invalid', @collection.errors.full_messages.to_sentence) unless @collection.save

          render json: { collection: presenter.collection(@collection.reload, details: true) }
        end

        def destroy
          @collection.destroy
          render json: { deleted: true }
        end

        def follow
          @collection.page_collection_followings.find_or_create_by(user_id: @current_api_user.id)
          render json: { collection: presenter.collection(@collection.reload, details: true) }
        end

        def unfollow
          @collection.page_collection_followings.where(user_id: @current_api_user.id).destroy_all
          render json: { collection: presenter.collection(@collection.reload, details: true) }
        end

        def report
          @collection.page_collection_reports.create(user_id: @current_api_user.id)
          render json: { reported: true }
        end

        def submissions
          rows = @collection.pending_submissions.includes(:user, content: %i[universe user]).to_a
          render json: { submissions: rows.select(&:content).map { |submission| presenter.submission(submission) } }
        end

        def create_submission
          owner = @collection.user_id == @current_api_user.id
          page  = find_page_param(PAGE_TYPES)
          return render_api_error(:not_found, 'page_not_found', 'No such page.') if page.nil?
          unless owner || (@collection.allow_submissions? && @collection.privacy == 'public' && Array(@collection.page_types).include?(page.class.name))
            return render_api_error(:forbidden, 'not_accepting', "This collection isn't taking that submission.")
          end

          submission = PageCollectionSubmission.new(
            page_collection: @collection, content: page, user: @current_api_user,
            explanation: params[:explanation].to_s, submitted_at: DateTime.current
          )
          return render_api_error(:unprocessable_entity, 'invalid', submission.errors.full_messages.to_sentence) unless submission.save

          render json: { submission: presenter.submission(submission.reload), accepted: submission.accepted_at.present? }, status: :created
        end

        def approve
          return unless owner_of!(@submission.page_collection)

          unless @submission.accepted_at?
            @submission.accept!
            @submission.user.notifications.create(
              message_html:     "<div>Your <span class='#{@submission.content.class.text_color}'>#{ERB::Util.h(@submission.content.name)}</span> #{ERB::Util.h(@submission.content_type.downcase)} submission to <span class='#{PageCollection.text_color}'>#{ERB::Util.h(@submission.page_collection.title)}</span> was approved!</div>",
              icon:             PageCollection.icon,
              icon_color:       PageCollection.color,
              happened_at:      DateTime.current,
              passthrough_link: Rails.application.routes.url_helpers.page_collection_path(@submission.page_collection),
              reference_code:   'approved-in-collection'
            )
          end
          render json: { submission: presenter.submission(@submission.reload) }
        end

        def pass
          return unless owner_of!(@submission.page_collection)

          @submission.destroy
          render json: { deleted: true }
        end

        def destroy_submission
          return unless owner_of!(@submission.page_collection)

          @submission.destroy
          render json: { deleted: true }
        end

        def add_pick
          submission = @collection.accepted_submissions.find(params[:submission_id])
          taken      = @collection.editor_picks_ordered.pluck(:editor_pick_position)
          position   = (1..6).find { |pos| !taken.include?(pos) }
          return render_api_error(:unprocessable_entity, 'picks_full', "A collection can have at most 6 Editor's Picks.") if position.nil? && !submission.editor_pick?

          submission.update!(editor_pick_position: position) unless submission.editor_pick?
          render json: { editor_picks: picks_json }
        end

        def move_pick
          submission = @collection.accepted_submissions.find(params[:submission_id])
          position   = params[:position].to_i
          return render_api_error(:unprocessable_entity, 'invalid', 'position must be 1 to 6.') unless (1..6).cover?(position)

          PageCollectionSubmission.transaction do
            other = @collection.page_collection_submissions.find_by(editor_pick_position: position)
            if other && other != submission
              old = submission.editor_pick_position
              other.update!(editor_pick_position: nil)
              submission.update!(editor_pick_position: position)
              other.update!(editor_pick_position: old) if old
            else
              submission.update!(editor_pick_position: position)
            end
          end
          render json: { editor_picks: picks_json }
        end

        def remove_pick
          @collection.page_collection_submissions.find(params[:submission_id]).update!(editor_pick_position: nil)
          render json: { editor_picks: picks_json }
        end

        private

        def set_collection
          @collection = PageCollection.find(params[:id])
        end

        def set_submission
          @submission = PageCollectionSubmission.find(params[:id])
        end

        def require_readable!
          return if @collection.privacy == 'public' || (signed_in? && @collection.user_id == @current_api_user.id)

          render_api_error(:not_found, 'not_found', 'That Collection is not public.')
        end

        def require_owner!
          owner_of!(@collection)
        end

        def owner_of!(collection)
          return true if signed_in? && collection.user_id == @current_api_user.id

          render_api_error(:forbidden, 'forbidden', "Only the collection's owner can do that.")
          false
        end

        def collection_params
          attrs = params.permit(*EDITABLE).to_h.symbolize_keys
          attrs[:privacy] = attrs[:privacy].to_s if attrs.key?(:privacy)
          if attrs.key?(:privacy) && !%w[private public].include?(attrs[:privacy])
            raise ActiveRecord::RecordInvalid, PageCollection.new.tap { |c| c.errors.add(:privacy, 'must be "private" or "public"') }
          end
          attrs
        end

        def page_types_param
          Array(params[:page_types]).map(&:to_s) & PAGE_TYPES
        end

        def sorted(pages)
          case params[:sort].to_s
          when 'alphabetical'  then pages.reorder(cached_content_name: :asc)
          when 'chronological' then pages.reorder(accepted_at: :asc)
          when 'shuffle'       then pages.reorder(Arel.sql(random_sql))
          else pages.reorder(accepted_at: :desc)
          end
        end

        # The viewer's pages this collection would take, by type: { "Character" => [pages] }
        def submittable_pages
          return {} unless signed_in?

          owner = @collection.user_id == @current_api_user.id
          return {} unless owner || (@collection.allow_submissions? && @collection.privacy == 'public')

          Array(@collection.page_types).select { |type| PAGE_TYPES.include?(type) }.each_with_object({}) do |type, pages|
            rows = @current_api_user.send(type.downcase.pluralize).order(:name).limit(500)
            pages[type] = rows.map { |page| { id: page.id, uuid: page.try(:uuid), name: page.name } }
          end
        end

        def picks_json
          @collection.editor_picks_ordered.includes(:user, :content).map { |submission| presenter.submission(submission) }
        end

        def random_sql
          'RANDOM()' # Postgres and SQLite both
        end
      end
    end
  end
end
