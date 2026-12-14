require "rails_helper"

# Records can only be deleted by the people they belong to.
RSpec.describe "Ownership checks on deletes", type: :request do
  let(:turbo) { { "Accept" => "text/vnd.turbo-stream.html" } }

  before { allow(LdapLookup).to receive(:is_member_of_group?).and_return(false) }

  describe "DELETE /application/delete_attachment/:id" do
    let(:owner) { FactoryBot.create(:user) }
    let(:other_user) { FactoryBot.create(:user) }
    let(:answer) { LoanAnswer.create!(user: owner, loan_question: FactoryBot.create(:loan_question)) }
    let!(:attachment) do
      answer.attachments.attach(io: StringIO.new("%PDF-1.4"), filename: "permit.pdf", content_type: "application/pdf")
      answer.attachments.first
    end

    it "lets the owner delete an attachment on their own answer" do
      mock_login(owner)

      expect { delete delete_attachment_path(attachment), headers: { "HTTP_REFERER" => profile_url } }
        .to change { answer.attachments.reload.count }.by(-1)
      expect(response).to have_http_status(:see_other)
    end

    it "refuses to delete another user's attachment" do
      mock_login(other_user)

      expect { delete delete_attachment_path(attachment) }.not_to change { answer.attachments.reload.count }
      expect(response).to redirect_to(collections_path)
      expect(response).to have_http_status(:see_other)
    end

    it "refuses attachments that are not on an answer, such as a collection image" do
      collection = FactoryBot.create(:collection)
      collection.image.attach(io: StringIO.new("png"), filename: "logo.png", content_type: "image/png")
      mock_login(other_user)

      expect { delete delete_attachment_path(collection.image.attachment) }
        .not_to change { collection.reload.image.attached? }.from(true)
    end

    it "requires sign-in" do
      expect { delete delete_attachment_path(attachment) }.not_to change { answer.attachments.reload.count }
    end
  end

  describe "checkout removals" do
    let(:collection) { FactoryBot.create(:collection) }
    let(:item) { FactoryBot.create(:item, collection: collection) }
    let(:preparation) { FactoryBot.create(:preparation, item: item) }
    let!(:someone_elses_checkout) { Checkout.create! }
    let!(:their_requestable) do
      someone_elses_checkout.requestables.create!(preparation: preparation, item: item, count: 1,
                                                  preparation_type: preparation.prep_type, item_name: item.name,
                                                  collection: collection.division)
    end
    let!(:their_unavailable) { someone_elses_checkout.unavailables.create!(item: item, preparation_type: preparation.prep_type) }
    let!(:their_no_longer_available) do
      someone_elses_checkout.no_longer_availables.create!(item_name: item.name, preparation_type: preparation.prep_type,
                                                          collection: collection.division)
    end

    it "cannot remove a requestable from another visitor's checkout" do
      expect { post checkout_remove_path, params: { id: their_requestable.id }, headers: turbo }
        .not_to change(Requestable, :count)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No matching preparation found in checkout.")
    end

    it "cannot remove an unavailable item from another visitor's checkout" do
      expect { post checkout_remove_unavailable_path, params: { id: their_unavailable.id }, headers: turbo }
        .not_to change(Unavailable, :count)
    end

    it "cannot remove a no-longer-available item from another visitor's checkout" do
      expect { post checkout_remove_no_longer_available_path, params: { id: their_no_longer_available.id }, headers: turbo }
        .not_to change(NoLongerAvailable, :count)
    end

    it "still removes items from the visitor's own checkout" do
      post checkout_add_path, params: { id: preparation.id }, headers: turbo
      own = Requestable.where.not(checkout_id: someone_elses_checkout.id).last

      expect { post checkout_remove_path, params: { id: own.id }, headers: turbo }
        .to change(Requestable, :count).by(-1)
      expect(Requestable.exists?(their_requestable.id)).to be(true)
    end
  end
end
