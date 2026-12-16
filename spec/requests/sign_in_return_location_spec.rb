require "rails_helper"

# After signing in, visitors return to the page they were on, kept in their own session.
RSpec.describe "Return location after sign-in", type: :request do
  let(:collection) { FactoryBot.create(:collection) }
  let(:user) { FactoryBot.create(:user) }

  before { allow(LdapLookup).to receive(:is_member_of_group?).and_return(false) }

  it "returns to the last page opened before signing in" do
    get collection_path(collection)
    get search_items_path, params: { q: { country_cont: "USA" } }

    mock_login(user)

    expect(response).to have_http_status(:redirect)
    expect(CGI.unescape(response.location)).to end_with("/items/search?q[country_cont]=USA")
  end

  it "returns to quick search results with their query" do
    match = FactoryBot.create(:item, collection: collection, country: "Testland")
    other = FactoryBot.create(:item, collection: collection, country: "USA")
    quick = "country_case_insensitive_or_state_province_case_insensitive_or_identifications_scientific_name_or_identifications_vernacular_name_cont"

    post quick_search_items_path, params: { q: { quick => "testland" } }
    follow_redirect!
    expect(response.body).to include(match.catalog_number)

    mock_login(user)

    expect(CGI.unescape(response.location)).to end_with("/items/quick_search?q[#{quick}]=testland")
    follow_redirect! # quick search
    follow_redirect! # its results
    expect(response.body).to include(match.catalog_number)
    expect(response.body).not_to include(other.catalog_number)
  end

  it "returns to a page that asked for sign-in" do
    get profile_path
    expect(response).to redirect_to(new_user_session_path)

    mock_login(user)

    expect(response).to redirect_to(profile_path)
  end

  it "does not remember data requests or the export, only the page they came from" do
    get search_items_path
    get map_items_path(format: :json)
    get export_to_csv_path(format: :csv)

    mock_login(user)

    expect(response).to redirect_to(search_items_path)
  end

  it "does not remember URLs too long for the session cookie" do
    get collection_path(collection)
    get search_items_path, params: { q: { country_cont: "x" * ApplicationController::MAX_RETURN_LOCATION_LENGTH } }

    mock_login(user)

    expect(response).to redirect_to(collection_path(collection))
  end

  it "goes to the home page when nothing was remembered" do
    mock_login(user)

    expect(response).to redirect_to(root_path)
  end

  it "does not send a visitor to the page another visitor opened" do
    open_session { |other| other.get collection_path(collection) }

    mock_login(user)

    expect(response).to redirect_to(root_path)
  end
end
