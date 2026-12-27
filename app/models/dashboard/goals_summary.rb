module Dashboard
  # The rows the dashboard's savings-goals card lists: the family's active
  # goals (neither completed nor archived) in the goals index's own display
  # order, cut to the handful a summary card holds. Reading progress through
  # the goal's own figures keeps the card in step with the goals page and the
  # Plan hub: `progress_amount_money` is the saved amount counted toward the
  # target (what the card's figure shows) and `progress_percent` is the matching
  # share, both frozen for a goal that has completed.
  #
  # Each goal carries its own currency, so amounts are formatted one goal at a
  # time rather than summed into a family-currency total.
  class GoalsSummary
    LIMIT = 4

    Row = Data.define(:goal, :name, :percent, :amount_money, :target_money, :needs_attention?)

    # @param goals [Array<Goal>] already prepared, as Goal.active_prepared_for returns
    def initialize(goals, limit: LIMIT)
      @goals = goals
      @limit = limit
    end

    def rows
      @rows ||= shown.map { |goal| row_for(goal) }
    end

    # Every goal beyond the rows the card lists.
    def more_count
      @more_count ||= [ @goals.size - @limit, 0 ].max
    end

    private
      def shown
        @goals.first(@limit)
      end

      def row_for(goal)
        Row.new(
          goal: goal,
          name: goal.name,
          percent: goal.progress_percent.clamp(0, 100),
          amount_money: goal.progress_amount_money,
          target_money: goal.target_amount_money,
          needs_attention?: goal.needs_attention?
        )
      end
  end
end
