class ApplicationController < ActionController::Base
  include ApplicationHelper
  include Pundit::Authorization
  unless Rails.env.development?
    rescue_from StandardError, with: :render_500
    rescue_from ActiveRecord::RecordNotFound, with: :render_404
    rescue_from ActiveRecord::QueryCanceled, with: :render_503
  end
  rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  # allow_browser versions: :modern
  before_action :store_return_location, if: :storable_return_location?
  before_action :authenticate_user!
  before_action :set_render_checkout
  before_action :initialize_checkout, unless: :skip_checkout_initialization?
  before_action :set_checkout_active_count, unless: :skip_checkout_initialization?
  around_action :prosopite_scan, if: -> { Rails.env.development? && defined?(Prosopite) }

  before_action :make_q

  def pundit_user
    whitelisted_params = params.permit(:id, :collection_id, :preview)
    { user: current_user, role: session[:role], collection_ids: session[:collection_ids], params: whitelisted_params }
  end

  def delete_attachment
    delete_file = ActiveStorage::Attachment.find(params[:id])
    # Only the owner may delete attachments on their own loan or collection answers.
    raise Pundit::NotAuthorizedError unless own_answer_attachment?(delete_file)

    delete_file.purge
    redirect_back(fallback_location: root_path, status: :see_other)
  end
  
  private

  def own_answer_attachment?(attachment)
    owner = attachment.record
    (owner.is_a?(LoanAnswer) || owner.is_a?(CollectionAnswer)) && owner.user_id == current_user&.id
  end

  def render_404
    respond_to do |format|
      format.html { render 'errors/not_found', status: :not_found, layout: 'error' }
      format.json { render json: { error: 'Not Found' }, status: :not_found }
    end

  end

  # Used by rate_limit (e.g. ItemsController#export_to_csv).
  def render_429
    respond_to do |format|
      format.html { render 'errors/too_many_requests', status: :too_many_requests, layout: 'error' }
      format.json { render json: { error: 'Too Many Requests' }, status: :too_many_requests }
      # The CSV export link requests .csv; answer with the HTML error page instead of raising UnknownFormat.
      format.any { render 'errors/too_many_requests', status: :too_many_requests, layout: 'error', formats: [:html], content_type: 'text/html' }
    end
  end

def prosopite_scan
  Prosopite.scan
  yield
ensure
  Prosopite.finish
end

 

  def render_500(exception)
    # Prevent infinite loops by checking if we're already handling an error
    if @handling_error
      Rails.logger.error "Error while already handling an error in render_500"
      return render plain: "Internal Server Error", status: :internal_server_error
    end
    @handling_error = true
    
    # Log the error for debugging
    Rails.logger.error "Internal Server Error: #{exception.class} - #{exception.message}"
    Rails.logger.error exception.backtrace.join("\n") if exception.backtrace
    
    begin
      respond_to do |format|
        format.html { render 'errors/internal_server_error', status: :internal_server_error, layout: 'error' }
        format.json { render json: { error: 'Internal Server Error' }, status: :internal_server_error }
      end
    rescue => e
      # If rendering the error page fails, fall back to a simple response
      Rails.logger.error "Error rendering error page: #{e.message}"
      render plain: "Internal Server Error", status: :internal_server_error
    ensure
      @handling_error = false
    end
  end

  def render_503(exception)
    # Prevent infinite loops by checking if we're already handling an error
    if @handling_error
      Rails.logger.error "Error while already handling an error in render_503"
      return render plain: "Service Unavailable", status: :service_unavailable
    end
    @handling_error = true
    
    # Log the error for debugging
    Rails.logger.error "Service Unavailable: #{exception.class} - #{exception.message}"
    Rails.logger.error exception.backtrace.join("\n") if exception.backtrace
    
    begin
      respond_to do |format|
        format.html { render 'errors/service_unavailable_error', status: :service_unavailable, layout: 'error' }
        format.json { render json: { error: 'Service Unavailable' }, status: :service_unavailable }
      end
    rescue => e
      # If rendering the error page fails, fall back to a simple response
      Rails.logger.error "Error rendering error page: #{e.message}"
      render plain: "Service Unavailable", status: :service_unavailable
    ensure
      @handling_error = false
    end
  end

  def user_not_authorized
    flash[:alert] = "You are not authorized to perform this action."
    # 303 so a refused DELETE/PATCH is followed with a GET, not repeated against collections_path.
    redirect_to(collections_path, status: :see_other)
  end

  # Back to the last page the visitor opened before signing in (see store_return_location).
  # Devise keeps it in the visitor's own session and returns only its path.
  def after_sign_in_path_for(resource)
    stored_location_for(resource) || root_path
  end

  def set_render_checkout
    @render_checkout = true
  end

  # Content of the page's <meta name="robots"> tag, or nil for none (index normally).
  #
  # - Outside production (staging), no page is indexed.
  # - In production, search results and other listings that exist in endless URL
  #   variations (filters, sorting, paging) are marked with noindex_page!. Collection
  #   and item pages stay indexable, so they are what appears in Google.
  def robots_directive
    @robots_directive || ("noindex, nofollow" unless Rails.configuration.x.search_engine_indexing)
  end
  helper_method :robots_directive

  # Use as a before_action on search and listing pages.
  def noindex_page!
    @robots_directive = "noindex, nofollow"
  end

  # Request parameters that turn a listing into a search result or a later page.
  # q is the item search; q1 the filter form on a collection page.
  LISTING_PARAMS = %w[q q1 page per sort].freeze

  # Use as a before_action on features too expensive to offer to anonymous visitors
  # (and so to scrapers). Answers HTML with a redirect to sign in, JSON with 401.
  def require_sign_in!(message)
    return if user_signed_in?

    respond_to do |format|
      format.json { render json: { error: message }, status: :unauthorized }
      format.any { redirect_to new_user_session_path, alert: message, status: :see_other }
    end
  end

  def listing_variant?
    LISTING_PARAMS.any? { |key| params.key?(key) }
  end

  def skip_checkout_initialization?
    # Skip checkout initialization for API endpoints, static pages, etc.
    request.format.json? || 
    params[:controller] == 'errors' ||
    params[:action] == 'health_check'
  end

  def initialize_checkout
    @checkout = Checkout.find_by(id: session[:checkout_id]) if session[:checkout_id].present?

    # Visitors get an unsaved checkout. It is saved only when something is added to it
    # (persist_checkout!), so browsing never writes a cart row.
    @checkout ||= Checkout.new

    return unless user_signed_in?
    return if @checkout.user_id == current_user.id

    # First request after signing in (or a user without a cart yet).
    anonymous_cart = @checkout if @checkout.persisted? && @checkout.user_id.nil?
    user_checkout = Checkout.find_by(user_id: current_user.id)

    if user_checkout
      merge_checkouts(anonymous_cart, user_checkout) if anonymous_cart
      @checkout = user_checkout
    elsif anonymous_cart
      anonymous_cart.update!(user: current_user)
    else
      @checkout = Checkout.new(user: current_user)
    end
    session[:checkout_id] = @checkout.id
  end

  # Call before adding anything to @checkout.
  def persist_checkout!
    return if @checkout.persisted?

    @checkout.save!
    session[:checkout_id] = @checkout.id
  end

  def set_checkout_active_count
    @checkout_active_count = @checkout&.requestables&.available_in_cart&.count.to_i
  end

  def checkout_availability
    alert = ""
    @checkout.requestables.includes(:item, :preparation).each do |requestable|
      preparation = requestable.preparation
      item = requestable.item
      if item.present?
        if preparation.present?
          if preparation.count == 0
            @checkout.unavailables.create(item: item, preparation_type: requestable.preparation_type)
            alert += "#{requestable.preparation_type} "
            requestable.destroy
          else
            requestable.update(count: preparation.count) if preparation.count < requestable.count
          end
        else
          @checkout.unavailables.create(item: item, preparation_type: requestable.preparation_type)
          alert += "#{requestable.preparation_type} "
          requestable.destroy
        end
      else
        @checkout.no_longer_availables.create(item_name: requestable.item_name, preparation_type: requestable.preparation_type, collection: requestable.collection)
        alert += "#{requestable.preparation_type} "
        requestable.destroy
      end
    end
    # Preparations and cart entries are loaded once for all unavailable items, not per item.
    unavailables = @checkout.unavailables.to_a
    if unavailables.any?
      preparations = Preparation.where(item_id: unavailables.map(&:item_id)).order(:id)
                                .each_with_object({}) { |prep, by_key| by_key[[prep.item_id, prep.prep_type]] ||= prep }
      in_cart = @checkout.requestables.where.not(preparation_id: nil).pluck(:preparation_id).to_set
      unavailables.each do |unavailable|
        preparation = preparations[[unavailable.item_id, unavailable.preparation_type]]
        if preparation.present? && preparation.count > 0 && in_cart.include?(preparation.id)
          unavailable.destroy
        end
      end
    end
    set_checkout_active_count
    alert
  end

  # Moves everything from the cart the visitor filled before signing in into the
  # cart the user saved in earlier sessions, then deletes the anonymous cart.
  # Preparations the user already has are not added twice.
  def merge_checkouts(anonymous_cart, user_checkout)
    Checkout.transaction do
      already_in_cart = user_checkout.requestables.where.not(preparation_id: nil).pluck(:preparation_id)
      moving = anonymous_cart.requestables.where.not(preparation_id: nil)
      moving = moving.where.not(preparation_id: already_in_cart) if already_in_cart.any?

      moving.update_all(checkout_id: user_checkout.id)
      anonymous_cart.unavailables.update_all(checkout_id: user_checkout.id)
      anonymous_cart.no_longer_availables.update_all(checkout_id: user_checkout.id)

      # Whatever was not moved (duplicates) goes with the anonymous cart.
      Requestable.where(checkout_id: anonymous_cart.id).delete_all
      anonymous_cart.delete
      user_checkout.touch
    end
  rescue ActiveRecord::ActiveRecordError => e
    # The user keeps their saved cart; the anonymous cart is left for the purger.
    Rails.logger.error "Checkout merge failed (#{anonymous_cart.id} -> #{user_checkout.id}): #{e.class} - #{e.message}"
  end

  def make_q
    @q = Item.ransack(params[:q])
  end

  # Remember the page a signed-out visitor is on, so signing in returns there.
  # Pages that need sign-in are remembered by Devise itself when it redirects to sign in.
  def store_return_location
    if controller_name == "items" && (action_name == "quick_search" || action_name == "export_to_csv")
      session.delete("user_return_to")
    else
      store_location_for(:user, request.fullpath)
    end
  end

  # Full pages only: not JSON, CSV, Turbo Stream or Turbo Frame requests, nor the sign-in pages.
  # Exclude CSV exports from return-page tracking regardless of format: /export_to_csv without
  # .csv suffix has HTML format initially, so it would overwrite the remembered search page.
  # Very long search URLs are skipped, so they can't overflow the 4 KB session cookie.
  MAX_RETURN_LOCATION_LENGTH = 1500

  def storable_return_location?
    return false if controller_name == "items" && action_name == "export_to_csv"
    
    request.get? && request.format.html? && !request.xhr? && !turbo_frame_request? &&
      !devise_controller? && !user_signed_in? && request.fullpath.length <= MAX_RETURN_LOCATION_LENGTH
  end

  def log_postgres_global_session_stats
    return unless ENV["LOG_PG_SESSION_STATS"] == "1"
    controller ||= self.class.name
    action ||= action_name
    rows = ActiveRecord::Base.connection.exec_query(<<~SQL)
      SELECT COALESCE(state, 'unknown') AS state, count(*) AS count
      FROM pg_stat_activity
      WHERE backend_type = 'client backend'
      AND datname = current_database()
      GROUP BY 1;
    SQL

    state_counts = rows.to_a.to_h { |row| [row["state"], row["count"].to_i] }

    Rails.logger.info { "++++++++++++++++++++++++++++++++ [pg_stat_activity] session stats for #{controller}##{action}: #{state_counts.inspect}" }
    Rails.logger.info { "++++++++++++++++++++++++++++++++ [pg_stat_activity] sessions active=#{state_counts.fetch('active', 0)} idle=#{state_counts.fetch('idle', 0)}" }
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.warn { "++++++++++++++++++++++++++++++++ [pg_stat_activity] session stats unavailable: #{e.class} - #{e.message}" }
  end

end
