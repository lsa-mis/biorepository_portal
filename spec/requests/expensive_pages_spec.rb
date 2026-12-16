require "rails_helper"

# Item 4 of the bot-traffic plan: the metrics page over all items is cached and runaway
# queries are cancelled. Paging is not limited: every visitor can see all results.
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

  it "lets anonymous visitors open any results page" do
    [search_items_path, collection_path(collection), search_collection_path(collection)].each do |path|
      get path, params: { page: 1000 }

      expect(response).to have_http_status(:ok), "#{path} refused page 1000"
    end
  end

  it "cancels queries that run longer than the statement timeout" do
    expect(ActiveRecord::Base.connection.select_value("SHOW statement_timeout")).to eq(ENV.fetch("DB_STATEMENT_TIMEOUT", "30s"))
  end
end
