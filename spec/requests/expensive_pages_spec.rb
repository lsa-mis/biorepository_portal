require "rails_helper"

# Item 4 of the bot-traffic plan: the metrics page over all items is cached, anonymous
# visitors can't page arbitrarily deep, and runaway queries are cancelled.
RSpec.describe "Expensive pages", type: :request do
  let(:collection) { FactoryBot.create(:collection) }
  let!(:item) { FactoryBot.create(:item, collection: collection, country: "USA", decimal_latitude: 42.3, decimal_longitude: -83.7) }

  describe "metrics cache" do
    # The test environment uses a null cache store, which never stores anything.
    let(:memory) { ActiveSupport::Cache::MemoryStore.new }
    before { allow(Rails).to receive(:cache).and_return(memory) }

    def build_report_calls
      calls = 0
      allow_any_instance_of(MetricsController).to receive(:build_reports).and_wrap_original do |original, *args|
        calls += 1
        original.call(*args)
      end
      -> { calls }
    end

    it "computes the reports over all items once and serves them from the cache" do
      calls = build_report_calls

      2.times do
        get metrics_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(collection.division)
      end

      expect(calls.call).to eq(1)
    end

    it "computes filtered reports every time" do
      calls = build_report_calls

      2.times { get metrics_path, params: { q: { country_cont: "USA" } } }

      expect(calls.call).to eq(2)
    end

    it "recomputes after the cache is cleared (as an import does)" do
      calls = build_report_calls

      get metrics_path
      MetricsCache.clear
      get metrics_path

      expect(calls.call).to eq(2)
    end

    it "recomputes after a collection changes" do
      calls = build_report_calls

      get metrics_path
      collection.update!(division: "Renamed division")
      get metrics_path

      expect(calls.call).to eq(2)
      expect(response.body).to include("Renamed division")
    end

    it "caches the map data over all items" do
      locations = 0
      allow_any_instance_of(MetricsController).to receive(:map_locations).and_wrap_original do |original, *args|
        locations += 1
        original.call(*args)
      end

      2.times { get map_items_path(format: :json) }

      expect(response.parsed_body.size).to eq(1)
      expect(locations).to eq(1)
    end
  end

  describe "page depth for anonymous visitors" do
    let(:max) { ApplicationController::MAX_ANONYMOUS_PAGE }

    it "allows pages up to the limit" do
      get search_items_path, params: { page: max }
      expect(response).not_to have_http_status(:forbidden)

      get collection_path(collection), params: { page: max }
      expect(response).not_to have_http_status(:forbidden)
    end

    it "asks to sign in beyond the limit" do
      [search_items_path, collection_path(collection), search_collection_path(collection)].each do |path|
        get path, params: { page: max + 1 }

        expect(response).to have_http_status(:forbidden), "#{path} allowed page #{max + 1}"
        expect(response.body).to include("Sign in to see more results")
      end
    end

    it "does not limit signed-in users" do
      allow(LdapLookup).to receive(:is_member_of_group?).and_return(false)
      mock_login(FactoryBot.create(:user))

      get search_items_path, params: { page: max + 1 }

      expect(response).not_to have_http_status(:forbidden)
    end
  end

  it "cancels queries that run longer than the statement timeout" do
    expect(ActiveRecord::Base.connection.select_value("SHOW statement_timeout")).to eq(ENV.fetch("DB_STATEMENT_TIMEOUT", "30s"))
  end
end
