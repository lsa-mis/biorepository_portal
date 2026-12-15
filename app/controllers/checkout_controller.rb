class CheckoutController < ApplicationController
  skip_before_action :authenticate_user!
 
  def show
    @render_checkout = false
    alert = checkout_availability
    @checkout.reload if @checkout.persisted?
    set_active_requestables
    set_saved_requestables
    flash.now[:alert] = alert + " preparation(s) are no longer available and have been removed from Checkout." if alert.present?
  end

  def add
    @preparation = Preparation.find(params[:id])
    with_persisted_checkout do
      @checkout.requestables.create(preparation: @preparation, count: 1, item_id: @preparation.item_id, preparation_type:
        @preparation.prep_type, item_name: @preparation.item.name, collection: @preparation.item.collection.division)
    end

      # Reload the checkout to ensure the new requestable is included in the association
      @checkout.requestables.reload
      set_active_requestables
      set_saved_requestables
      set_checkout_active_count

    respond_to do |format|
      format.turbo_stream do
        flash.now[:notice] = "Preparation added to checkout."
        render turbo_stream: [turbo_stream.replace('checkout',
                                                   partial: 'checkout/checkout',
                                                   locals: { checkout: @checkout }),
                              turbo_stream.update('total', partial: 'checkout/total'),
                              turbo_stream.update('total1', partial: 'checkout/total'),
                              turbo_stream.update('flash', partial: 'layouts/flash'),
                              turbo_stream.update(
                                "checkout_item_#{@preparation.item_id}",
                                partial: 'items/item_card',
                                locals: { item: @preparation.item }
                              ),
                              turbo_stream.update(
                                "checkout_item_in_collection#{@preparation.item_id}",
                                partial: 'collections/item_card',
                                locals: { item: @preparation.item }
                              ),
                              turbo_stream.update(
                                "checkout_item_row_#{@preparation.item_id}",
                                partial: 'collections/preparation_for_checkout',
                                locals: { item: @preparation.item }
                              )]
      end
    end
  end

  def change
    @preparation = Preparation.find(params[:id])
    count = params[:count].to_i
    current_requestable = @checkout.requestables.find_by(preparation_id: @preparation.id)
    if current_requestable 
      if count > 0
        current_requestable.update(count: count)
        notice = "Preparation edited checkout."
      elsif count <= 0
        current_requestable.destroy
        notice = "Preparation removed from checkout."
      end
    else
      notice = "No matching preparation found in checkout."
    end

    # Reload the checkout to ensure the updated requestable is included in the association
    @checkout.requestables.reload
    set_active_requestables
    set_saved_requestables
    set_checkout_active_count

    respond_to do |format|
      format.turbo_stream do
        flash.now[:notice] = notice
        render turbo_stream: [turbo_stream.replace('checkout',
                                                   partial: 'checkout/checkout',
                                                   locals: { checkout: @checkout }),
                                                   turbo_stream.update('total', partial: 'checkout/total'),
                                                   turbo_stream.update('total1', partial: 'checkout/total'),
                              turbo_stream.update('flash', partial: 'layouts/flash')]
      end
    end

  end

  def remove
    authorize @checkout if current_user
    # Scoped to this visitor's checkout, so nobody can remove items from another cart by id.
    if @checkout.requestables.find_by(id: params[:id])&.destroy
      flash.now[:notice] = "Preparation removed from checkout."
    else
      flash.now[:alert] = "No matching preparation found in checkout."
    end
    @checkout.requestables.reload # Reload the association to reflect the destroyed record
    set_active_requestables
    set_saved_requestables
    set_checkout_active_count
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [turbo_stream.replace('checkout',
                                                  partial: 'checkout/checkout',
                                                  locals: { checkout: @checkout }),
                              turbo_stream.update('total', partial: 'checkout/total'),
                              turbo_stream.update('total1', partial: 'checkout/total'),
                              turbo_stream.update('flash', partial: 'layouts/flash')]
      end
    end
  end

  def remove_preparation
    @preparation = Preparation.find(params[:id])
    requestable = @checkout.requestables.find_by(preparation_id: @preparation.id)
    if requestable
      requestable.destroy
      flash.now[:notice] = "Preparation removed from checkout."
    else
      flash.now[:alert] = "No matching preparation found in checkout."
    end
    @checkout.requestables.reload # Reload the association to reflect the destroyed record
    set_checkout_active_count
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
                              turbo_stream.update('total', partial: 'checkout/total'),
                              turbo_stream.update('total1', partial: 'checkout/total'),
                              turbo_stream.update('flash', partial: 'layouts/flash'),
                              turbo_stream.update(
                                "checkout_item_#{@preparation.item_id}",
                                partial: 'items/item_card',
                                locals: { item: @preparation.item }
                              ),
                              turbo_stream.update(
                                "checkout_item_in_collection#{@preparation.item_id}",
                                partial: 'collections/item_card',
                                locals: { item: @preparation.item }
                              ),
                              turbo_stream.update(
                                "checkout_item_row_#{@preparation.item_id}",
                                partial: 'collections/preparation_for_checkout',
                                locals: { item: @preparation.item }
                              )]
      end
    end
  end

  def save_for_later
    @preparation = Preparation.find(params[:id])
    current_requestable = @checkout.requestables.find_by(preparation_id: @preparation.id)
    if current_requestable
      current_requestable.update(saved_for_later: true)
      flash.now[:notice] = "Preparation saved for later."
    else
      flash.now[:alert] = "Preparation not found in checkout."
    end
    @checkout.requestables.reload # Reload the association to reflect the updated record
    set_active_requestables
    set_saved_requestables
    set_checkout_active_count
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [turbo_stream.replace('checkout',
                                                   partial: 'checkout/checkout',
                                                   locals: { checkout: @checkout }),
                              turbo_stream.update('total', partial: 'checkout/total'),
                              turbo_stream.update('total1', partial: 'checkout/total'),
                              turbo_stream.update('flash', partial: 'layouts/flash')]
      end
    end
  end

  def move_back
    @preparation = Preparation.find(params[:id])
    current_requestable = @checkout.requestables.find_by(preparation_id: @preparation.id)
    if current_requestable
      current_requestable.update(saved_for_later: false)
      flash.now[:notice] = "Preparation moved back to checkout."
    else
      flash.now[:alert] = "Preparation not found in saved for later."
    end
    @checkout.requestables.reload # Reload the association to reflect the updated record
    set_active_requestables
    set_saved_requestables
    set_checkout_active_count
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [turbo_stream.replace('checkout',
                                                   partial: 'checkout/checkout',
                                                   locals: { checkout: @checkout }),
                              turbo_stream.update('total', partial: 'checkout/total'),
                              turbo_stream.update('total1', partial: 'checkout/total'),
                              turbo_stream.update('flash', partial: 'layouts/flash')]
      end
    end
  end

  def remove_unavailable
    authorize @checkout if current_user
    if @checkout.unavailables.find_by(id: params[:id])&.destroy
      flash.now[:notice] = "Item removed from checkout."
    else
      flash.now[:alert] = "No matching item found in checkout."
    end
    @checkout.unavailables.reload  # Reload the association to reflect the destroyed record
    set_active_requestables
    set_saved_requestables
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [turbo_stream.replace('checkout',
                                                  partial: 'checkout/checkout',
                                                  locals: { checkout: @checkout }),
                              turbo_stream.update('flash', partial: 'layouts/flash')]
      end
    end
  end

  def remove_no_longer_available
    authorize @checkout if current_user
    if @checkout.no_longer_availables.find_by(id: params[:id])&.destroy
      flash.now[:notice] = "Item removed from checkout."
    else
      flash.now[:alert] = "No matching item found in checkout."
    end
    @checkout.no_longer_availables.reload  # Reload the association to reflect the destroyed record
    set_active_requestables
    set_saved_requestables
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [turbo_stream.replace('checkout',
                                                  partial: 'checkout/checkout',
                                                  locals: { checkout: @checkout }),
                              turbo_stream.update('flash', partial: 'layouts/flash')]
      end
    end
  end

  private

  def set_active_requestables
    @all_requestables = @checkout.requestables.active_in_checkout
                                .order(:id)
                                .includes(:preparation, item: [ :collection, :preparations, :current_identification ])
    @loan_unavailable, @loan_available = @all_requestables.partition do |requestable|
      requestable.item.collection.no_loan_requests
    end
  end

  def set_saved_requestables
    @saved_requestables = @checkout.requestables
                                  .saved_for_later
                                  .includes(preparation: { item: [ :collection, :current_identification, :preparations ] })
                                  .order(:id)
  end

end
