require "rails_helper"

# <meta name="robots"> and rel="nofollow": production's collection and item pages may
# appear in Google; search results and every page on staging may not.
RSpec.describe "Search engine indexing", type: :request do
  let(:collection) { FactoryBot.create(:collection) }
  let!(:item) { FactoryBot.create(:item, collection: collection) }

  def robots_meta
    Nokogiri::HTML(response.body).at('meta[name="robots"]')&.[]("content")
  end

  def links_to(path_start)
    Nokogiri::HTML(response.body).css("a[href^='#{path_start}']")
  end

  context "in production" do
    around do |example|
      original = Rails.configuration.x.search_engine_indexing
      Rails.configuration.x.search_engine_indexing = true
      example.run
    ensure
      Rails.configuration.x.search_engine_indexing = original
    end

    it "lets the home page, collections, collection pages and item pages be indexed" do
      [root_path, collections_path, collection_path(collection), item_path(item)].each do |path|
        get path
        expect(response).to have_http_status(:ok), "#{path} returned #{response.status}"
        expect(robots_meta).to be_nil, "#{path} has robots meta #{robots_meta.inspect}"
      end
    end

    it "keeps search results out of the index" do
      get search_items_path, params: { q: { country_cont: "USA" } }
      expect(robots_meta).to eq("noindex, nofollow")

      get search_collection_path(collection)
      expect(robots_meta).to eq("noindex, nofollow")

      get metrics_path
      expect(robots_meta).to eq("noindex, nofollow")
    end

    it "keeps filtered, sorted and paged collection listings out of the index" do
      %w[q q1 page per sort].each do |key|
        get collection_path(collection), params: { key => (key.start_with?("q") ? { country_cont: "USA" } : "2") }
        expect(robots_meta).to eq("noindex, nofollow"), "?#{key}= is indexable"
      end
    end

    it "marks the navbar's search links nofollow on every page" do
      get collection_path(collection)

      %w[/items/search /saved_searches /metrics].each do |path|
        expect(links_to(path)).to be_present
        expect(links_to(path).map { |a| a["rel"] }).to all(include("nofollow")), "#{path} link can be followed"
      end
    end

    it "marks page links nofollow" do
      FactoryBot.create_list(:item, 3, collection: collection)

      get collection_path(collection), params: { per: 1 }
      page_links = Nokogiri::HTML(response.body).css("a.page-link[href]")

      expect(page_links).to be_present
      expect(page_links.map { |a| a["rel"] }).to all(include("nofollow"))
    end
  end

  context "outside production (staging)" do
    it "keeps every page out of the index" do
      [root_path, collection_path(collection), item_path(item)].each do |path|
        get path
        expect(robots_meta).to eq("noindex, nofollow"), "#{path} is indexable"
      end
    end
  end
end
