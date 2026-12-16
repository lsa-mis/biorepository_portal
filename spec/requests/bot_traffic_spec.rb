require "rails_helper"

# Guards against the per-request database writes that let bot traffic grow the database
# (December 2026 spike): checkouts, search statistics, and full CSV exports.
RSpec.describe "Bot traffic hardening", type: :request do
  let(:browser_ua) { "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15" }
  let(:collection) { FactoryBot.create(:collection) }
  let!(:item) { FactoryBot.create(:item, collection: collection, country: "USA") }
  let!(:preparation) { FactoryBot.create(:preparation, item: item) }
  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }
  let(:search_params) { { q: { country_cont: "USA" } } }

  # mock_login runs the SAML callback, which looks up group membership in LDAP.
  # CI can't reach LDAP, so the lookup would fail and the user would stay signed out.
  before { allow(LdapLookup).to receive(:is_member_of_group?).and_return(false) }

  describe "anonymous checkouts" do
    it "does not create a checkout when an anonymous visitor only browses" do
      expect {
        get root_path
        get collections_path
        get collection_path(collection)
        get item_path(item)
        get search_items_path, params: search_params
        get checkout_path
      }.not_to change(Checkout, :count)
      expect(response).to have_http_status(:ok)
    end

    it "creates one checkout on the first add and reuses it afterwards" do
      other = FactoryBot.create(:preparation, item: item)

      expect {
        post checkout_add_path, params: { id: preparation.id }, headers: turbo
        post checkout_add_path, params: { id: other.id }, headers: turbo
      }.to change(Checkout, :count).by(1)
      expect(Checkout.last.requestables.count).to eq(2)
    end

    it "keeps a signed-in user's saved checkout intact when they had no anonymous cart" do
      user = FactoryBot.create(:user)
      user_checkout = Checkout.create!(user: user)
      user_checkout.requestables.create!(preparation: preparation, item: item, count: 1,
                                         preparation_type: preparation.prep_type, item_name: item.name,
                                         collection: collection.division)

      mock_login(user)
      get checkout_path

      expect(response).to have_http_status(:ok)
      expect(user_checkout.requestables.reload.count).to eq(1)
      expect(response.body).to include(item.display_name)
    end
  end

  describe "search statistics" do
    it "records searches from a returning visitor" do
      get root_path, headers: { "User-Agent" => browser_ua } # receives the session cookie

      expect {
        get search_items_path, params: search_params, headers: { "User-Agent" => browser_ua }
      }.to change(SearchStatistic, :count)
    end

    it "records searches from signed-in users" do
      mock_login(FactoryBot.create(:user))

      expect {
        get search_items_path, params: search_params, headers: { "User-Agent" => "python-requests/2.32" }
      }.to change(SearchStatistic, :count)
    end

    it "skips a visitor that never sent back the session cookie" do
      expect {
        get search_items_path, params: search_params, headers: { "User-Agent" => browser_ua }
      }.not_to change(SearchStatistic, :count)
      expect(response).to have_http_status(:ok)
    end

    it "skips self-identified crawlers even when they keep cookies" do
      get root_path, headers: { "User-Agent" => "Bytespider" }

      expect {
        get search_items_path, params: search_params, headers: { "User-Agent" => "Mozilla/5.0 (compatible; Bytespider)" }
      }.not_to change(SearchStatistic, :count)
    end
  end

  describe "CSV export rate limit" do
    # The test environment uses a null cache store, which never counts. Back the
    # controller's store with a real in-memory one for this example.
    before do
      allow(LdapLookup).to receive(:is_member_of_group?).and_return(false)
      mock_login(FactoryBot.create(:user))
      memory = ActiveSupport::Cache::MemoryStore.new
      allow(ItemsController.cache_store).to receive(:increment) { |*args, **opts| memory.increment(*args, **opts) }
    end

    it "allows a few exports per IP, then answers 429" do
      ItemsController::EXPORT_LIMIT.times do
        get export_to_csv_path(format: :csv)
        expect(response).to have_http_status(:ok)
      end

      get export_to_csv_path(format: :csv)
      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to include("Too many downloads")
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("Please wait a few minutes and try again.")
    end

    it "ignores X-Forwarded-For from a client that connects directly" do
      ItemsController::EXPORT_LIMIT.times do |n|
        get export_to_csv_path(format: :csv), headers: { "X-Forwarded-For" => "198.51.100.#{n + 1}" }, env: { "REMOTE_ADDR" => "203.0.113.10" }
      end

      get export_to_csv_path(format: :csv), headers: { "X-Forwarded-For" => "198.51.100.99" }, env: { "REMOTE_ADDR" => "203.0.113.10" }
      expect(response).to have_http_status(:too_many_requests)
    end

    it "counts each IP separately" do
      ItemsController::EXPORT_LIMIT.times { get export_to_csv_path(format: :csv), env: { "REMOTE_ADDR" => "198.51.100.1" } }

      get export_to_csv_path(format: :csv), env: { "REMOTE_ADDR" => "198.51.100.2" }
      expect(response).to have_http_status(:ok)
    end
  end

  describe "state-changing links" do
    %w[
      /application/delete_attachment/1
      /delete_image/1
      /app_preferences/delete_image/1
      /app_preference/foo/yes
      /add_item_to_checkout/1
    ].each do |path|
      it "does not route GET #{path}" do
        expect { Rails.application.routes.recognize_path(path, method: :get) }
          .to raise_error(ActionController::RoutingError)
      end
    end
  end
end
