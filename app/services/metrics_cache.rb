# Cache for the metrics reports over all items (the metrics page without a search).
#
# That page groups and counts every item about ten times, and it is the version bots
# and the navbar link open. Filtered reports (?q=...) come in endless variations, so
# they are not cached.
#
# Entries are cleared when items are imported (the only way item data changes) and when
# a collection is created, updated or deleted. TTL is only a safety net.
module MetricsCache
  TTL = 1.day
  REPORTS_KEY = "metrics/all_items/reports/v1"
  MAP_KEY = "metrics/all_items/map/v1"

  module_function

  def fetch(key, &block)
    Rails.cache.fetch(key, expires_in: TTL, &block)
  end

  def clear
    [REPORTS_KEY, MAP_KEY].each { |key| Rails.cache.delete(key) }
  end
end
