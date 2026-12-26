# Nightly sweep keeping every family's occurrence window materialized (the
# sync-triggered pipeline covers synced families; this catches manual-only
# families that never sync). Runs before GenerateInsightsJob so generators
# see fresh occurrences. Families with history but no recurring series yet
# also get detection scheduled here: they have no sync hooks and nothing
# else ever sweeps them (see #schedule_detection_sweep).
class GenerateRecurringOccurrencesJob < ApplicationJob
  queue_as :scheduled
  sidekiq_options lock: :until_executed, on_conflict: :log

  def perform(family_id = nil)
    if family_id.nil?
      fan_out
    else
      generate_for_family(family_id)
    end
  end

  private
    def fan_out
      Family.find_each do |family|
        next if family.recurring_transactions_disabled?

        self.class.perform_later(family.id)
      end
    end

    def generate_for_family(family_id)
      family = Family.find_by(id: family_id)
      return unless family
      return if family.recurring_transactions_disabled?

      # Shares the pipeline's per-family lock so the nightly sweep and the
      # sync-triggered pipeline serialize against each other.
      RecurringTransaction::Pipeline.with_family_lock(family_id) do
        family.recurring_transactions.active.includes(:recurrence_rules).find_each do |series|
          RecurringTransaction::OccurrenceGenerator.new(series).generate!
        end
      end

      schedule_detection_sweep(family)
    end

    # A family whose transactions arrived by a one-time (CSV/manual) import
    # never fires the sync-completion hook, so its history sits unidentified
    # forever unless something new syncs in -- exactly the family the bills
    # detection was written for. Until detection produces ANY series
    # (suggested counts: confirmation is still up to the user), this nightly
    # visitor keeps asking the debounced, family-locked identification job to
    # sweep the family's old data. The re-arm is throttled so a family whose
    # history holds no recurring shape at all is re-attempted weekly, not
    # nightly.
    def schedule_detection_sweep(family)
      return if family.recurring_transactions.exists?
      return unless family.entries.exists?

      cache_key = "recurring_detection_swept:#{family.id}"
      return if Rails.cache.read(cache_key)
      Rails.cache.write(cache_key, Time.current.to_f, expires_in: 7.days)

      RecurringTransaction.identify_patterns_for(family)
    end
end
