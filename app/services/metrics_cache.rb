# Cache for the metrics reports over all items (the metrics page without a search).
#
# That page groups and counts every item about ten times, and it is the version bots
# and the navbar link open. Filtered reports (?q=...) come in endless variations, so
# they are not cached.
#
# Entries are cleared when items are imported (the only way item data changes) and when
# a collection is created, updated or deleted. TTL is only a safety net.
#
# Clearing starts a new generation instead of deleting entries. Every key includes the
# generation read before its computation started, so a request that read the data
# before an import and finishes after it writes its result under the old generation,
# where nothing reads it again (it expires after TTL). Deleting the keys would let that
# request write its old result back as the current one.
module MetricsCache
  TTL = 1.day
  REPORTS_KEY = "metrics/all_items/reports/v1"
  MAP_KEY = "metrics/all_items/map/v1"
  GENERATION_KEY = "metrics/all_items/generation"

  module_function

  def fetch(key, &block)
    Rails.cache.fetch("#{key}/#{generation}", expires_in: TTL, &block)
  end

  def clear
    Rails.cache.write(GENERATION_KEY, new_generation)
  end

  # Random, not a counter: if the cache evicts the generation, the next one can't
  # match a generation used before, so old entries are never picked up again.
  # unless_exist keeps a concurrent clear from being overwritten by a request that
  # found no generation.
  def generation
    Rails.cache.read(GENERATION_KEY) || begin
      Rails.cache.write(GENERATION_KEY, new_generation, unless_exist: true)
      Rails.cache.read(GENERATION_KEY)
    end
  end

  def new_generation
    SecureRandom.hex(8)
  end
end
