namespace :checkouts do
  desc "Delete empty and abandoned anonymous checkouts (schedule daily, e.g. as a Hatchbox cron job)"
  task purge_anonymous: :environment do
    result = AnonymousCheckoutPurger.call
    message = "checkouts:purge_anonymous deleted #{result[:empty]} empty and #{result[:abandoned]} abandoned anonymous checkouts"
    Rails.logger.info message
    puts message
  end
end
