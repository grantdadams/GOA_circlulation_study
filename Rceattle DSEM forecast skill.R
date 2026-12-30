# Do the DSEM models forecast recruitment better than assuming mean recruitment?
#
# For each model, remove the last 3 to 7 years of data, refit, and forecast
# given the known catch under:
#   "dsem": recruitment is projected by the DSEM
#   "mean": recruitment is set to its historical mean
#
# Run after "Rceattle DSEM models.R".

# Load packages and data ----
library(Rceattle)   # dev-DSEM, >= 5.57.0.9002
library(dplyr)
library(tidyr)
source("Setup environmental data.R")   # creates envdata, the DSEM covariates
dir.create("Results", showWarnings = FALSE)


# Settings ----
# Number of years removed.
peels <- 3:7

# Stock and submodel = name of the fitted model saved in Models/
models <- c(
  "ATF iid"        = "atf_iid_mod",
  "ATF direct"     = "atf_direct_mod",
  "ATF full"       = "atf_full_mod",
  "ATF tran"       = "atf_sem_tran",
  "ATF prey"       = "atf_sem_prey",
  "ATF hab"        = "atf_sem_hab",
  "NORK iid"       = "nork_iid_mod",
  "NORK direct"    = "nork_direct_mod",
  "NORK full"      = "nork_full_mod",
  "NORK tran"      = "nork_sem_tran",
  "NORK prey"      = "nork_sem_prey",
  "NORK hab"       = "nork_sem_hab",
  "Pollock iid"    = "pk_iid_mod",
  "Pollock direct" = "pk_direct_mod",
  "Pollock full"   = "pk_full_mod",
  "Pollock tran"   = "pk_sem_tran",
  "Pollock prey"   = "pk_sem_prey",
  "Pollock hab"    = "pk_sem_hab",
  "Pcod iid"       = "cod_iid_mod",
  "Pcod direct"    = "cod_direct_mod",
  "Pcod full"      = "cod_full_mod",
  "Pcod tran"      = "cod_sem_tran",
  "Pcod prey"      = "cod_sem_prey",
  "Pcod hab"       = "cod_sem_hab")


# Function to evaluate a model and forecast ----
# Forecasts are compared to a reference and "naive" forecast:
#   - the same model fit to all years (SSB, biomass, and recruitment "R"), or
#   - the observed survey index ("index_fleet_" and the fleet number).
#
# MASE:  mean absolute error of the forecast / that of the naive forecast
# RMSSE: the same comparison using root mean squared error
# Values below 1 mean the forecast beat the naive forecast.
score_forecast <- function(model, forecast_rec, phase) {

  # Re-standardize the covariates use the range of peeled years
  # Avoids data leakage
  covariates <- intersect(names(model$data_list$env_data),
                          setdiff(names(envdata), "Year"))

  skill <- hindcast_skill(
    model,
    peels = peels,
    forecast_rec = forecast_rec,
    reference = c("model", "observed"),
    rescale = covariates,
    fit_control = fit_control(
      phase = phase,
      getsd = FALSE)) # standard errors are not needed and use a lot of memory

  squared_error <- skill$by_year %>%
    filter(!is.na(naive)) %>% # MASE also drops these
    group_by(Object, species, `Forecast year`) %>%
    summarise(mse_forecast = mean((forecast - reference)^2, na.rm = TRUE),
              mse_naive    = mean((naive - reference)^2, na.rm = TRUE),
              .groups = "drop") %>%
    mutate(rmsse = sqrt(mse_forecast / mse_naive))

  skill$mase %>%
    left_join(squared_error, by = c("Object", "species", "Forecast year"))
}


# Score models ----
scores_file <- "Results/forecast_skill_scores.Rdata"
scores <- data.frame()
if (file.exists(scores_file)) load(scores_file)

for (model_name in names(models)) {
  if (model_name %in% scores$model) next # already scored

  model_file <- paste0("Models/", models[model_name], ".Rdata")
  if (!file.exists(model_file)) {
    message("Not fitted, skipped: ", model_name)
    next
  }
  load(model_file)
  model <- get(models[model_name])

  # Refit with the same phasing as the original fit
  phase <- model$run_config$fit_control$phase

  # If either forecast fails, print the error and move on to the next model
  model_scores <- try(bind_rows(
    dsem = score_forecast(model, forecast_rec = "model", phase = phase),
    mean = score_forecast(model, forecast_rec = "mean", phase = phase),
    .id = "rule"))
  if (inherits(model_scores, "try-error")) {
    message("Failed, skipped: ", model_name)
    next
  }

  scores <- bind_rows(scores, mutate(model_scores, model = model_name))
  save(scores, file = scores_file)
  message("Done: ", model_name)
}


# Compare the forecasts ----
# One row per model, quantity, and forecast year.
# ratio < 1 means the DSEM forecast had less error than mean recruitment.
forecast_skill <- scores %>%
  select(model, rule, Object, `Forecast year`, species,
         mase, rmsse, mae_forecast, mse_forecast, mae_naive) %>%
  pivot_wider(names_from = rule,
              values_from = c(mase, rmsse, mae_forecast, mse_forecast, mae_naive)) %>%
  mutate(stock     = sub(" .*", "", model), # text before the space
         submodel  = sub(".* ", "", model), # text after the space
         ratio     = mae_forecast_dsem / mae_forecast_mean,
         ratio_mse = mse_forecast_dsem / mse_forecast_mean)

write.csv(forecast_skill, "Results/forecast_skill.csv", row.names = FALSE)


# * By forecast year, across all models ----
skill_by_horizon <- forecast_skill %>%
  filter(Object %in% c("ssb", "biomass", "R")) %>%
  group_by(Object, `Forecast year`) %>%
  summarise(n                = sum(is.finite(ratio)),
            median_ratio     = median(ratio, na.rm = TRUE),
            median_ratio_mse = median(ratio_mse, na.rm = TRUE),
            dsem_better      = sum(ratio < 1, na.rm = TRUE),
            .groups = "drop")

write.csv(skill_by_horizon, "Results/forecast_skill_by_horizon.csv", row.names = FALSE)


# * Recruitment, by stock and submodel ----
# Each submodel is scored against its own fit to all years, so use this table to
# compare the two forecasts within a submodel, not to rank submodels.
skill_by_submodel <- forecast_skill %>%
  filter(Object == "R") %>%
  group_by(stock, submodel) %>%
  summarise(n          = sum(is.finite(ratio)),
            ratio      = median(ratio, na.rm = TRUE),
            ratio_mse  = median(ratio_mse, na.rm = TRUE),
            mase_dsem  = median(mase_dsem, na.rm = TRUE),
            rmsse_dsem = median(rmsse_dsem, na.rm = TRUE),
            .groups = "drop")

write.csv(skill_by_submodel, "Results/forecast_skill_by_submodel.csv", row.names = FALSE)


# * Survey indices, by stock and submodel ----
# All submodels of a stock are scored against the same observations, so this
# table can be used to compare submodels. MASE is NA where a survey has no
# observation in the last year before the forecast.
skill_by_survey <- forecast_skill %>%
  filter(grepl("index_fleet_", Object)) %>%
  group_by(stock, submodel, Object) %>%
  summarise(n         = sum(is.finite(mase_dsem)),
            mase_dsem = median(mase_dsem, na.rm = TRUE),
            mase_mean = median(mase_mean, na.rm = TRUE),
            ratio     = median(ratio, na.rm = TRUE),
            .groups = "drop")

write.csv(skill_by_survey, "Results/forecast_skill_observed.csv", row.names = FALSE)
