require 'rails_helper'

RSpec.describe CheckoutController, type: :request do
  let!(:collection) { FactoryBot.create(:collection) }
  let!(:item) { FactoryBot.create(:item, collection: collection) }
  let!(:preparation) { FactoryBot.create(:preparation, item: item) }
  let!(:identification) { FactoryBot.create(:identification, item: item) }

  context 'Checkout Functionality' do

    it 'returns 200' do
      get checkout_path
      expect(response).to have_http_status(200)
    end

    it 'should display Checkout and Save for Later on the index page, but not Send Loan Request' do
      get checkout_path
      expect(response.body).to include("Checkout")
      expect(response.body).to include("Saved for Later")
      expect(response.body).not_to include("Sign In to Send Loan Request")
    end

    it 'should add to checkout' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include(preparation.item.display_name)
    end

    it 'should add information request only items to checkout' do
      information_only_collection = FactoryBot.create(
        :collection,
        division: 'Info Only',
        admin_group: 'info-only-admins',
        no_loan_requests: true
      )
      information_only_item = FactoryBot.create(:item, collection: information_only_collection)
      information_only_preparation = FactoryBot.create(:preparation, item: information_only_item)

      post checkout_add_path, params: { id: information_only_preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)

      get checkout_path
      expect(response.body).to include(information_only_preparation.item.display_name)
      expect(response.body).to include('(1)')
      expect(response.body).to include('Information Request')
      expect(response.body).not_to include('Sign In to Send Loan Request')
    end

    it 'should display Send Loan Request Button when there are preparations in the cart' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("Send Loan Request")
    end

    it 'should be saved for later' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("MPABI")
      post checkout_save_for_later_path, params: { id: preparation.id }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("Move to Checkout")
    end

    it 'should remove from checkout from Saved for Later' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("MPABI")
      post checkout_save_for_later_path, params: { id: preparation.id }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("Move to Checkout")
      post checkout_remove_path, params: { id: Requestable.find_by(preparation_id: preparation.id).id }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).not_to include("MPABI")
    end

    it 'should move back to checkout from Saved for Later' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("MPABI")
      post checkout_save_for_later_path, params: { id: preparation.id }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("Move to Checkout")
      post checkout_move_back_path, params: { id: preparation.id }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("You don't have any preparations saved for later.")
      expect(response.body).to include("MPABI")
    end

    it 'should remove from checkout' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("MPABI")
      post checkout_remove_path, params: { id: Requestable.find_by(preparation_id: preparation.id).id }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).not_to include("MPABI")
    end

    it 'should allow adding to count' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("MPABI")
      post checkout_change_path, params: { id: preparation.id, count: 3 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response.body).to include("<option selected=\"selected\" value=\"3\">3</option>")
      expect(response).to have_http_status(200)
      get checkout_path
      expect(response.body).to include("<option selected=\"selected\" value=\"3\">3</option>")
    end

    it 'does not count checkout items whose preparation is no longer available' do
      post checkout_add_path, params: { id: preparation.id, count: 1 }, headers: {'Accept' => 'text/vnd.turbo-stream.html'}
      expect(response).to have_http_status(200)

      get checkout_path
      expect(response.body).to include("(1)")

      preparation.update!(count: 0)

      get checkout_path
      expect(response.body).not_to include("(1)")
    end
  end

  describe 'GET #show with none role' do
    let!(:user) { FactoryBot.create(:user, first_name: 'John', last_name: 'Doe', affiliation: 'Test University') }

    before do
      uniqname = get_uniqname(user.email)
      allow(LdapLookup).to receive(:is_member_of_group?).with(uniqname, "lsa-biorepository-developers").and_return(false)
      allow(LdapLookup).to receive(:is_member_of_group?).with(uniqname, "lsa-biorepository-super-admins").and_return(false)
      allow(LdapLookup).to receive(:is_member_of_group?).with(uniqname, collection.admin_group).and_return(false)
      mock_login(user)
    end

    it 'should not display Send Loan Request Button when there are no preparations in the cart' do
      get checkout_path
      expect(response).to have_http_status(200)
      expect(response.body).not_to include("Send Loan Request")
    end

  end


  describe "signing in with an anonymous cart" do
    let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }
    let(:user) { FactoryBot.create(:user) }

    # mock_login runs the SAML callback, which looks up group membership in LDAP.
    before { allow(LdapLookup).to receive(:is_member_of_group?).and_return(false) }

    def add_to_saved_cart(cart, prep)
      cart.requestables.create!(preparation: prep, item: prep.item, count: 1, preparation_type: prep.prep_type,
                                item_name: prep.item.name, collection: prep.item.collection.division)
    end

    it "merges the anonymous cart into the user's saved cart, without duplicates" do
      saved_cart = Checkout.create!(user: user)
      add_to_saved_cart(saved_cart, preparation)
      other = FactoryBot.create(:preparation, item: item)

      post checkout_add_path, params: { id: preparation.id }, headers: turbo # already in the saved cart
      post checkout_add_path, params: { id: other.id }, headers: turbo
      anonymous_cart = Checkout.find_by!(user_id: nil)
      anonymous_cart.unavailables.create!(item: item, preparation_type: "Skin")

      mock_login(user)
      get checkout_path

      expect(response).to have_http_status(:ok)
      expect(Checkout.exists?(anonymous_cart.id)).to be(false)
      expect(Checkout.where(user: user).count).to eq(1)
      expect(saved_cart.requestables.pluck(:preparation_id)).to contain_exactly(preparation.id, other.id)
      expect(saved_cart.unavailables.pluck(:preparation_type)).to eq(["Skin"])
    end

    it "makes the anonymous cart the user's cart when they have none" do
      post checkout_add_path, params: { id: preparation.id }, headers: turbo
      anonymous_cart = Checkout.find_by!(user_id: nil)

      mock_login(user)
      get checkout_path

      expect(anonymous_cart.reload.user_id).to eq(user.id)
      expect(response.body).to include(preparation.item.display_name)
    end

    it "does not create a cart for a signed-in user who only browses" do
      mock_login(user)

      expect {
        get root_path
        get checkout_path
      }.not_to change(Checkout, :count)
    end

    it "creates the user's cart on the first add" do
      mock_login(user)

      expect { post checkout_add_path, params: { id: preparation.id }, headers: turbo }.to change(Checkout, :count).by(1)
      expect(Checkout.last.user_id).to eq(user.id)
    end
  end

  describe "temporarily unavailable items" do
    let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }

    def unavailable_item(division:, scientific_name:, count:)
      other_collection = FactoryBot.create(:collection, division: division, admin_group: "#{division.downcase}-admins")
      other_item = FactoryBot.create(:item, collection: other_collection)
      FactoryBot.create(:identification, item: other_item, current: true, scientific_name: scientific_name)
      prep = FactoryBot.create(:preparation, item: other_item, prep_type: "Skin", count: count)
      [other_item, prep]
    end

    # Prosopite raises in the test environment when it sees an N+1 query.
    def without_n_plus_one_queries
      Prosopite.scan
      yield
    ensure
      Prosopite.finish
    end

    it "lists them without a query per item" do
      post checkout_add_path, params: { id: preparation.id }, headers: turbo
      cart = Checkout.find_by!(user_id: nil)
      first, = unavailable_item(division: "Birds", scientific_name: "Turdus migratorius", count: 0)
      second, = unavailable_item(division: "Fishes", scientific_name: "Salmo trutta", count: 0)
      cart.unavailables.create!(item: first, preparation_type: "Skin")
      cart.unavailables.create!(item: second, preparation_type: "Skin")

      without_n_plus_one_queries { get checkout_path }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Temporarily Unavailable", "Birds", "Turdus migratorius", "Fishes", "Salmo trutta")
    end

    it "removes an entry once its preparation is available and in the cart, and keeps the others" do
      post checkout_add_path, params: { id: preparation.id }, headers: turbo
      cart = Checkout.find_by!(user_id: nil)
      back, back_prep = unavailable_item(division: "Birds", scientific_name: "Turdus migratorius", count: 3)
      still_out, = unavailable_item(division: "Fishes", scientific_name: "Salmo trutta", count: 0)
      cart.requestables.create!(preparation: back_prep, item: back, count: 1, preparation_type: "Skin",
                                item_name: back.name, collection: "Birds")
      cart.unavailables.create!(item: back, preparation_type: "Skin")
      cart.unavailables.create!(item: still_out, preparation_type: "Skin")

      without_n_plus_one_queries { get checkout_path }

      expect(cart.unavailables.reload.map(&:item)).to eq([still_out])
    end
  end
end
