module Dashboard
  # The dashboard's budget card: what is left to spend in the current budget,
  # the share of it that is already spent, and the categories carrying the
  # most spending. The figures are the budget's own, read exactly as the
  # budget page reads them, so the card and the page cannot disagree.
  #
  # `available_to_spend` and `actual_spending` come back in the budget's major
  # units (the stored columns) rather than as Money, which is why each figure
  # goes through its `*_money` reader before it reaches a view. The card also
  # answers what the budget page's header does: whether spending has gone past
  # the budget (the remainder is then an overspend, not cash left) and whether
  # it is close enough to its limit to warn about.
  class BudgetSummary
    Row = Data.define(:name, :spent_money, :budgeted_money, :percent, :over_budget?)

    attr_reader :budget

    # @param budget [Budget] an existing, initialized budget
    def initialize(budget)
      @budget = budget
    end

    # Money still to spend; negative once spending has passed the budget.
    def available_money
      @available_money ||= budget.available_to_spend_money
    end

    def overspent?
      @overspent ||= budget.available_to_spend.negative?
    end

    # The overspend as a positive amount, nil while the budget still holds.
    def overspent_money
      available_money.abs if overspent?
    end

    def spent_money
      @spent_money ||= budget.actual_spending_money
    end

    def budgeted_money
      @budgeted_money ||= budget.budgeted_spending_money
    end

    def percent_spent
      @percent_spent ||= budget.percent_of_budget_spent.clamp(0, 100).round
    end

    # The filled part of the bar: the spent share while the budget holds, the
    # whole bar once spending has passed it.
    def bar_percent
      overspent? ? 100 : percent_spent
    end

    # The remaining figure's and the bar's tone, in the design system's
    # vocabulary: an overspend reads as destructive, a budget close to its
    # limit as a warning, everything else as on track.
    def tone
      if overspent?
        :destructive
      elsif budget.near_limit?
        :warning
      else
        :success
      end
    end

    # The categories with the most spending, ranked as the budget page ranks
    # them.
    def top_rows(limit: 4)
      budget.top_spending_categories(limit: limit).map do |budget_category|
        Row.new(
          name: budget_category.category.name,
          spent_money: budget_category.actual_spending_money,
          budgeted_money: budget_category.budgeted_spending_money,
          percent: budget_category.bar_width_percent.round,
          over_budget?: budget_category.over_budget?
        )
      end
    end
  end
end
