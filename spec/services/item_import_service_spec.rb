require 'rails_helper'

RSpec.describe ItemImportService do
  let(:collection) { create(:collection) }
  let(:user) { build(:user) }
  let(:csv_file) { Tempfile.new(['occurrence', '.csv']) }

  before do
    [
      ['occurrenceID', 'occurrence_id'],
      ['catalogNumber', 'catalog_number'],
      ['month', 'month_ignore'],
      ['eventDate', 'event_date'],
      ['decimalLatitude', 'decimal_latitude'],
      ['decimalLongitude', 'decimal_longitude'],
      ['individualCount', 'individual_count'],
      ['preparations', 'preparations', 'preparations']
    ].each do |specify_field, rails_field, table|
      create(:map_field, specify_field: specify_field, rails_field: rails_field, table: table || 'items')
    end
  end

  after { csv_file.close! }

  # bom: start the file with a UTF-8 byte order mark, as Excel's "CSV UTF-8" does.
  def import(rows, header: %w[occurrenceID catalogNumber month eventDate decimalLatitude decimalLongitude individualCount preparations], bom: false)
    csv_file.rewind
    csv_file.truncate(0) # each call imports only its own rows
    csv_file.write("﻿") if bom
    csv_file.write(CSV.generate { |csv| ([header] + rows).each { |row| csv << row } })
    csv_file.flush
    upload = Rack::Test::UploadedFile.new(csv_file.path, 'text/csv', original_filename: 'occurrence.csv')
    described_class.new(upload, collection.id, user).call
  end

  it 'creates items with their preparations' do
    result = import([['occ-1', 'CAT-1', '9', '2024-09-16', '42.28', '-83.74', '2', 'Whole - 1: BC1: in ethanol']])

    item = Item.find_by!(occurrence_id: 'occ-1')
    expect(result[:errors]).to eq(0)
    expect(item).to have_attributes(catalog_number: 'CAT-1', decimal_latitude: 42.28, decimal_longitude: -83.74,
                                    event_date_start: Date.new(2024, 9, 16), individual_count: 2)
    expect(item.preparations.pluck(:prep_type, :count, :barcode)).to eq([['Whole', 1, 'BC1']])
  end

  it 'reads values from the matching column when a header is not mapped' do
    header = %w[occurrenceID unmappedColumn catalogNumber eventDate decimalLatitude decimalLongitude individualCount preparations]
    import([['occ-1', 'junk', 'CAT-1', '2024-09-16', '42.28', '-83.74', '2', 'Whole']], header: header)

    expect(Item.find_by!(occurrence_id: 'occ-1')).to have_attributes(catalog_number: 'CAT-1', decimal_latitude: 42.28)
  end

  it 'stores blank numeric fields as nil instead of zero' do
    import([['occ-1', 'CAT-1', '', '', '', '', '', 'Whole']])

    expect(Item.find_by!(occurrence_id: 'occ-1')).to have_attributes(decimal_latitude: nil, decimal_longitude: nil,
                                                                      individual_count: nil, event_date_start: nil)
  end

  it 'parses a month/day/two-digit-year date as a single date, not a range' do
    import([['occ-1', 'CAT-1', '9', '9/16/24', '', '', '', 'Whole']])

    expect(Item.find_by!(occurrence_id: 'occ-1')).to have_attributes(event_date_start: Date.new(2024, 9, 16), event_date_end: nil)
  end

  it 'puts a two-digit year that would be in the future in the previous century' do
    import([['occ-1', 'CAT-1', '5', '5/3/65', '', '', '', 'Whole']])

    expect(Item.find_by!(occurrence_id: 'occ-1').event_date_start).to eq(Date.new(1965, 5, 3))
  end

  it 'parses an ISO date range' do
    import([['occ-1', 'CAT-1', '9', '2024-09-16/2024-09-20', '', '', '', 'Whole']])

    expect(Item.find_by!(occurrence_id: 'occ-1')).to have_attributes(event_date_start: Date.new(2024, 9, 16),
                                                                      event_date_end: Date.new(2024, 9, 20))
  end

  it 'parses an ISO date range with times' do
    import([['occ-1', 'CAT-1', '9', '2024-09-16T10:30/2024-09-20T11:45', '', '', '', 'Whole']])

    expect(Item.find_by!(occurrence_id: 'occ-1')).to have_attributes(event_date_start: Date.new(2024, 9, 16),
                                                                      event_date_end: Date.new(2024, 9, 20))
  end

  it 'parses a date with a time and time zone' do
    import([['occ-1', 'CAT-1', '9', '2024-09-16T10:30:00-05:00', '', '', '', 'Whole']])

    expect(Item.find_by!(occurrence_id: 'occ-1')).to have_attributes(event_date_start: Date.new(2024, 9, 16), event_date_end: nil)
  end

  it 'reports an invalid event date' do
    result = import([['occ-1', 'CAT-1', '9', 'not a date', '', '', '', 'Whole']])

    expect(result[:errors]).to eq(1)
    expect(result[:note].join).to include("Invalid eventDate format")
  end

  it 'removes items that are not in the file and keeps items that are' do
    kept = create(:item, collection: collection, occurrence_id: 'occ-1')
    removed = create(:item, collection: collection, occurrence_id: 'occ-2')

    import([['occ-1', 'CAT-1', '', '', '', '', '', 'Whole']])

    expect(Item.exists?(kept.id)).to be(true)
    expect(Item.exists?(removed.id)).to be(false)
  end

  it 'does not delete an existing item whose update fails' do
    item = create(:item, collection: collection, occurrence_id: 'occ-1')
    allow_any_instance_of(Item).to receive(:save).and_return(false)

    result = import([['occ-1', 'CAT-1', '', '', '', '', '', 'Whole']])

    expect(result[:errors]).to eq(1)
    expect(Item.exists?(item.id)).to be(true)
  end

  it 'removes an existing item whose row has no preparations' do
    item = create(:item, collection: collection, occurrence_id: 'occ-1')

    import([['occ-1', 'CAT-1', '', '', '', '', '', '']])

    expect(Item.exists?(item.id)).to be(false)
  end

  it 'handles a file saved with a UTF-8 byte order mark' do
    import([['occ-1', 'CAT-1', '', '', '', '', '', 'Whole']], bom: true)
    expect(File.binread(csv_file.path, 3).bytes).to eq([0xEF, 0xBB, 0xBF]) # the file really starts with a BOM

    expect(Item.find_by(occurrence_id: 'occ-1')).to be_present
  end

  describe 'preparations on re-import' do
    def import_preparations(preparations)
      import([['occ-1', 'CAT-1', '', '', '', '', '', preparations]])
    end

    def preparations
      Item.find_by!(occurrence_id: 'occ-1').preparations.order(:id)
    end

    def snapshot
      preparations.pluck(:id, :prep_type, :count, :barcode, :description)
    end

    it 'keeps ids and does not write when nothing changed' do
      import_preparations('Whole - 1: BC1: in ethanol; Tissue - 2')
      before = preparations.pluck(:id, :updated_at)

      import_preparations('Whole - 1: BC1: in ethanol; Tissue - 2')

      expect(preparations.pluck(:id, :updated_at)).to eq(before)
    end

    it 'updates a changed count in place' do
      import_preparations('Whole - 1: BC1; Tissue - 2')
      ids = preparations.ids

      import_preparations('Whole - 0: BC1; Tissue - 5')

      expect(snapshot).to eq([[ids[0], 'Whole', 0, 'BC1', nil], [ids[1], 'Tissue', 5, nil, nil]])
    end

    it 'updates an edited description in place when the barcode matches' do
      import_preparations('Whole - 1: BC1: in ethanol')
      id = preparations.first.id

      import_preparations('Whole - 1: BC1: in 70% ethanol')

      expect(snapshot).to eq([[id, 'Whole', 1, 'BC1', 'in 70% ethanol']])
    end

    it 'keeps the preparation when a barcode is added' do
      import_preparations('Whole - 1')
      id = preparations.first.id

      import_preparations('Whole - 1: BC1')

      expect(snapshot).to eq([[id, 'Whole', 1, 'BC1', nil]])
    end

    it 'creates new preparations and deletes the ones that are gone' do
      import_preparations('Whole - 1; Tissue - 2')
      whole_id = preparations.find_by!(prep_type: 'Whole').id

      import_preparations('Whole - 1; Skin - 1')

      expect(preparations.pluck(:prep_type)).to eq(%w[Whole Skin])
      expect(preparations.first.id).to eq(whole_id)
    end

    it 'treats a different barcode as a different preparation' do
      import_preparations('Tissue - 1: BC1')
      old_id = preparations.first.id

      import_preparations('Tissue - 1: BC2')

      expect(preparations.pluck(:barcode)).to eq(['BC2'])
      expect(preparations.first.id).not_to eq(old_id)
    end

    it 'matches preparations of the same type by barcode, whatever their order' do
      import_preparations('Tissue - 1: BC1; Tissue - 1: BC2')
      ids_by_barcode = preparations.pluck(:barcode, :id).to_h

      import_preparations('Tissue - 3: BC2; Tissue - 4: BC1')

      expect(preparations.pluck(:barcode, :id).to_h).to eq(ids_by_barcode)
      expect(preparations.pluck(:barcode, :count).to_h).to eq('BC1' => 4, 'BC2' => 3)
    end

    it 'matches same-type preparations without barcodes in file order' do
      import_preparations('Tissue - 1; Tissue - 2')
      ids = preparations.ids

      import_preparations('Tissue - 5; Tissue - 6')

      expect(preparations.pluck(:id, :count)).to eq([[ids[0], 5], [ids[1], 6]])
    end

    it 'keeps cart items pointing at their preparation' do
      import_preparations('Whole - 2: BC1')
      preparation = preparations.first
      requestable = create(:checkout).requestables.create!(
        preparation: preparation, item: preparation.item, count: 1,
        preparation_type: 'Whole', item_name: 'x', collection: collection.division
      )

      import_preparations('Whole - 3: BC1')

      expect(requestable.reload.preparation_id).to eq(preparation.id)
    end

    it 'keeps the old preparations when one of the new ones fails to save' do
      import_preparations('Whole - 1; Tissue - 2')
      before = snapshot
      allow_any_instance_of(Preparation).to receive(:save).and_wrap_original do |save, *args|
        save.receiver.prep_type == 'Skin' ? false : save.call(*args)
      end

      result = import_preparations('Whole - 9; Skin - 1')

      expect(result[:errors]).to eq(1)
      expect(snapshot).to eq(before)
    end
  end
end
