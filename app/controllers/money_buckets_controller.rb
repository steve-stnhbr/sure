# frozen_string_literal: true

# `GET /money_buckets` serves the money-at-a-glance breakdown for the signed
# in family's own data, as the lazy body of the desktop sidebar strip's
# popover (R7 wires the same endpoint into the mobile sheet). Auth and family
# tenancy come from ApplicationController's standard posture, same as the
# pages controller: every figure is computed from `Current.family` only, so
# there is no id or scope a foreign family could ever be handed.
class MoneyBucketsController < ApplicationController
  include MoneyBucketsHelper

  def show
    @bucket = cached_money_bucket

    render :show
  end
end
