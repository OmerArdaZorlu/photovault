# ---------------------------------------------------------------------------
# Cost guard rail.
#
# Everything in this stack is on a free tier, so the expected spend is a few
# cents of Key Vault operations. The budget is therefore not a forecast, it is
# a tripwire: if it ever fires, something was created that should not have been.
# ---------------------------------------------------------------------------

resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "${var.project}-monthly-budget"
  subscription_id = "/subscriptions/${var.subscription_id}"

  amount     = var.budget_amount
  time_grain = "Monthly"

  time_period {
    # Azure requires the start date to be the first day of a month.
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", time_static.created.rfc3339)
  }

  # Actual spend that has already happened.
  notification {
    enabled        = true
    threshold      = 50
    threshold_type = "Actual"
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }

  notification {
    enabled        = true
    threshold      = 100
    threshold_type = "Actual"
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }

  # Azure's own projection for the end of the month. This is the one that warns
  # you before the money is gone rather than after.
  notification {
    enabled        = true
    threshold      = 100
    threshold_type = "Forecasted"
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }

  lifecycle {
    # The start date is pinned at creation and Azure normalises it; without
    # this, a replaced time_static would try to move a budget that cannot move.
    ignore_changes = [time_period]
  }
}
