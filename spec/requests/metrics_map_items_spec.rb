require 'rails_helper'

RSpec.describe 'Metrics map_items', type: :request do
  let(:collection) { FactoryBot.create(:collection) }
  let!(:bird_item) { FactoryBot.create(:item, collection: collection, catalog_number: 'BIRD-001') }
  let!(:fish_item) { FactoryBot.create(:item, collection: collection, catalog_number: 'FISH-001') }

  # Item ids at single-item locations (each point is [lat, lng, count, item id])
  def map_item_ids
    JSON.parse(response.body).map(&:last)
  end

  it 'returns all items without a search query' do
    get map_items_path(format: :json)
    expect(response).to have_http_status(:ok)
    expect(map_item_ids).to contain_exactly(bird_item.id, fish_item.id)
  end

  context 'without signing in' do
    it 'refuses the map of a search' do
      get map_items_path(format: :json), params: { q: { catalog_number_cont: 'BIRD' } }
      expect(response).to have_http_status(:unauthorized)
    end

    it 'shows a sign-in link instead of the map of a search' do
      get metrics_path, params: { q: { catalog_number_cont: 'BIRD' } }
      expect(response.body).to include('to see the map of these search results')
      expect(response.body).not_to include('data-controller="items-map"')
    end

    it 'shows the map over all items' do
      get metrics_path
      expect(response.body).to include('data-controller="items-map"')
    end
  end

  # The map of a search needs sign-in
  def sign_in_user
    allow(LdapLookup).to receive(:is_member_of_group?).and_return(false)
    mock_login(FactoryBot.create(:user))
  end

  it 'returns only items matching a search query' do
    sign_in_user
    get map_items_path(format: :json), params: { q: { catalog_number_cont: 'BIRD' } }
    expect(map_item_ids).to contain_exactly(bird_item.id)
  end

  it 'returns only items matching advanced search groupings' do
    sign_in_user
    params = { q: { groupings: { '0' => { '0' => { 'field' => 'catalog_number_i_cont_any', 'value' => 'fish' } } } } }
    get map_items_path(format: :json), params: params
    expect(map_item_ids).to contain_exactly(fish_item.id)
  end

  it 'passes the search query to the map data url' do
    sign_in_user
    get metrics_path, params: { q: { catalog_number_cont: 'BIRD' } }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Search Results Map')
    expect(response.body).to include(CGI.escapeHTML(map_items_path(q: { catalog_number_cont: 'BIRD' }, format: :json)))
  end

  it 'shows the selected filters and item counts for an advanced search' do
    FactoryBot.create(:item, collection: collection, catalog_number: 'FISH-002', decimal_latitude: nil, decimal_longitude: nil)
    params = { q: { groupings: { '0' => { '0' => { 'field' => 'catalog_number_i_cont_any', 'value' => 'fish' } } } } }
    get metrics_path, params: params
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Catalog Number: "fish"')
    expect(response.body).to include("2 items from #{collection.division}.")
    expect(response.body).to include('1 with coordinates shown on the map.')
    expect(response.body).not_to include('search#removeFilter')
  end

  it 'shows the total for all items without a search query' do
    get metrics_path
    expect(response.body).to include("2 items from #{collection.division}.")
    expect(response.body).not_to include('Back to Search Results')
  end

  it 'returns one point per location with the number of items there' do
    FactoryBot.create_list(:item, 2, collection: collection, decimal_latitude: 42.280812, decimal_longitude: -83.743034)
    get map_items_path(format: :json)
    location = JSON.parse(response.body).find { |lat, lng, _count, _id| [lat, lng] == [42.280812, -83.743034] }
    expect(location[2]).to eq(2)
    expect(JSON.parse(response.body).size).to eq(3)
  end

  it 'finds the items at a location from the popup search link' do
    here = FactoryBot.create_list(:item, 2, collection: collection, decimal_latitude: 42.280812, decimal_longitude: -83.743034)
    get map_items_path(format: :json)
    lat, lng = JSON.parse(response.body).find { |_lat, _lng, count, _id| count == 2 }
    get search_items_path, params: { q: { decimal_latitude_eq: lat.to_s, decimal_longitude_eq: lng.to_s } }
    here.each { |item| expect(response.body).to include(item.catalog_number) }
    expect(response.body).not_to include(bird_item.catalog_number)
  end
end
