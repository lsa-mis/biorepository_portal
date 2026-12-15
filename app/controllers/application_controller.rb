class ApplicationController < ActionController::Base
  include ApplicationHelper
  include Pundit::Authorization
  unless Rails.env.development?
    rescue_from StandardError, with: :render_500
    rescue_from ActiveRecord::RecordNotFound, with: :render_404
    rescue_from ActiveRecord::QueryCanceled, with: :render_503
  end
  rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized
  # Declared after rescue_from StandardError, so it takes precedence.
  rescue_from Checkout::Gone, with: :checkout_gone

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  # allow_browser versions: :modern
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

  def after_sign_in_path_for(resource)
    session[:merge_checkouts] = true
    if $baseURL.present?
      $baseURL
    else
      root_path
    end
  end

  def set_render_checkout
    @render_checkout = true
  end

  def skip_checkout_initialization?
    # Skip checkout initialization for API endpoints, static pages, etc.
    request.format.json? || 
    params[:controller] == 'errors' ||
    params[:action] == 'health_check'
  end

  def initialize_checkout
    # Only query database if we don't have a checkout ID in session
    if session[:checkout_id].present?
      @checkout = Checkout.find_by(id: session[:checkout_id]) unless @checkout
    end

    # Anonymous visitors get an unsaved checkout; it is written to the database only when
    # something is added to it (see persist_checkout!). Creating a row on every page view
    # meant every cookieless bot request left an empty checkout behind.
    @checkout ||= Checkout.new

    # Handle user assignment efficiently
    if user_signed_in?
      # Look up any existing checkout for the current user
      user_checkout = Checkout.find_by(user_id: current_user.id)
      
      if user_checkout.present?
        Rails.logger.info "************************************ session[:merge_checkouts]: #{session[:merge_checkouts]}"
        Rails.logger.info "************************************ User has existing checkout with ID: #{user_checkout.id}"
        # An unsaved session checkout has nothing to merge. Its nil id must never reach
        # merge_checkouts, which deletes requestables by checkout_id.
        if session[:merge_checkouts] && @checkout.persisted? && @checkout.id != user_checkout.id
          merge_checkouts(@checkout, user_checkout)
          session.delete(:merge_checkouts)
          # Reload user_checkout to reflect merged requestables
          user_checkout.requestables.reload
        end
        @checkout = user_checkout
        session[:checkout_id] = @checkout.id
      elsif @checkout.user_id != current_user.id
        # Assign current checkout to user using update for efficiency
        @checkout.update(user_id: current_user.id)
        session[:checkout_id] = @checkout.id
      end
    end
  end

  # Call before adding anything to @checkout.
  def persist_checkout!
    return if @checkout.persisted?

    @checkout.save!
    session[:checkout_id] = @checkout.id
  end

  # Saves @checkout if needed and runs the block, which adds to the cart.
  #
  # @checkout was loaded at the start of the request, so the purger may have deleted
  # it since (an anonymous cart that had just expired). @checkout still reports
  # persisted?, so persist_checkout! can't tell. The entry's checkout lock can: it
  # raises Checkout::Gone before the INSERT. Then the visitor gets a new cart and the
  # block runs once more against it.
  def with_persisted_checkout
    retried = false
    begin
      persist_checkout!
      yield
    rescue Checkout::Gone
      raise if retried

      retried = true
      start_new_checkout
      retry
    end
  end

  def start_new_checkout
    session.delete(:checkout_id)
    @checkout = Checkout.new(user: current_user)
  end

  # Any other cart write that hit a deleted checkout (for example the availability
  # check on the checkout page). The cart and its entries are gone, so continue with
  # a new, empty one. Always redirect to a fixed path: never build the target from
  # the request.
  def checkout_gone
    start_new_checkout
    if request.get?
      redirect_to checkout_path, status: :see_other
    else
      redirect_to checkout_path, alert: "Your cart had expired. Please try again.", status: :see_other
    end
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
    @checkout.unavailables.each do |unavailable|
      preparation = Preparation.find_by(item: unavailable.item, prep_type: unavailable.preparation_type)
      if preparation.present?
        if preparation.count > 0 && @checkout.requestables.find_by(preparation_id: preparation.id).present?
          unavailable.destroy
        end
      end
    end
    set_checkout_active_count
    alert
  end

  def merge_checkouts(session_checkout, user_checkout)
    user_checkout_preparations_id = user_checkout.requestables.pluck(:preparation_id).compact
    
    requestables_to_create = []
    session_checkout.requestables.each do |requestable|
      next unless requestable.preparation_id.present?
      
      unless user_checkout_preparations_id.include?(requestable.preparation_id)
        # Collect data to create new requestables
        requestables_to_create << {
          checkout_id: user_checkout.id,
          preparation_id: requestable.preparation_id,
          saved_for_later: requestable.saved_for_later,
          count: requestable.count,
          item_id: requestable.item_id,
          preparation_type: requestable.preparation_type,
          item_name: requestable.item_name,
          collection: requestable.collection,
          created_at: Time.current,
          updated_at: Time.current
        }
      end
    end
    
    # Create new requestables in bulk
    Requestable.insert_all(requestables_to_create) if requestables_to_create.any?
    
    # IMPORTANT: Delete all requestables first, then destroy the checkout
    begin
      ActiveRecord::Base.transaction do
        # Checkout first, then entries: same lock order as AnonymousCheckoutPurger.
        Checkout.lock_for_entry_changes(session_checkout.id)
        Requestable.where(checkout_id: session_checkout.id).delete_all
        session_checkout.destroy
      end
      Rails.logger.info "***************************** Successfully merged and deleted session checkout #{session_checkout.id}"
    rescue ActiveRecord::ActiveRecordError => e
      # Database error during transaction
      Rails.logger.error "**************************** Failed to delete session checkout #{session_checkout.id}: #{e.message}"
    rescue => e
      # Any other unexpected error
      Rails.logger.error "**************************** Unexpected error during checkout merge: #{e.class} - #{e.message}"
      Rails.logger.error e.backtrace.join("\n") if e.backtrace
    end
  end
  
  def make_q
    @q = Item.ransack(params[:q])
  end

  def set_redirection_url
    unless user_signed_in?
      $baseURL = request.fullpath
    end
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
