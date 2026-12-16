require "rails_helper"

RSpec.describe MetricsCache do
  # The test environment uses a null cache store, which never stores anything.
  let(:memory) { ActiveSupport::Cache::MemoryStore.new }
  before { allow(Rails).to receive(:cache).and_return(memory) }

  it "computes once and then serves the cached result" do
    expect(described_class.fetch(described_class::REPORTS_KEY) { "first" }).to eq("first")
    expect(described_class.fetch(described_class::REPORTS_KEY) { "second" }).to eq("first")
  end

  it "recomputes after clear" do
    described_class.fetch(described_class::MAP_KEY) { "before import" }
    described_class.clear

    expect(described_class.fetch(described_class::MAP_KEY) { "after import" }).to eq("after import")
  end

  # A request reads the items, an import finishes and clears the cache, then the request
  # stores what it read. That old result must not become the cached one.
  it "does not let a computation that started before clear repopulate the cache" do
    [described_class::REPORTS_KEY, described_class::MAP_KEY].each do |key|
      result = described_class.fetch(key) do
        described_class.clear # the import finishes while this request computes
        "read before the import"
      end
      expect(result).to eq("read before the import") # this request still shows what it computed

      expect(described_class.fetch(key) { "read after the import" }).to eq("read after the import")
    end
  end

  it "keeps clearing when the cache has evicted the generation" do
    described_class.fetch(described_class::REPORTS_KEY) { "old" }
    memory.delete(described_class::GENERATION_KEY)

    expect(described_class.fetch(described_class::REPORTS_KEY) { "new" }).to eq("new")
  end

  # A request finds no generation; before it writes one, an import's clear publishes a
  # new generation. The request must adopt that one, not overwrite it.
  it "does not overwrite a generation another request has just set" do
    first_read = true
    current = nil
    allow(memory).to receive(:read).with(described_class::GENERATION_KEY).and_wrap_original do |original, *args|
      if first_read
        first_read = false
        described_class.clear # runs between this request's miss and its write
        current = original.call(*args)
        nil # the miss this request saw
      else
        original.call(*args)
      end
    end

    expect(described_class.generation).to eq(current)
    expect(memory.read(described_class::GENERATION_KEY)).to eq(current)
  end
end
