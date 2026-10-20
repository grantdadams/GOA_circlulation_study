# Forecast skill: does a DSEM forecast recruitment better than mean recruitment?
#
# For each fitted model, project the peeled years twice -- once with the DSEM latent states and once at the historical mean.
#
# Run after "Rceattle DSEM models - Grant.R" has saved the fits. Hours, not
# minutes: every model is refit once per peel per rule.
#
# SPEED. The loop below is serial over models and leaves the peels to
# retrospective()'s own `cores`. On a 12-core machine that was measured at one
# busy worker and ~2 h per cod model; running one MODEL per R session with
# `cores = 2` each saturated the machine and cut it to about an hour for five.
# If this looks hung, that is what is happening -- it is not. The cache below
# is per model, so several sessions can share it if they write to different
# files and the results are rbind()ed.
#
# Writes Results/forecast_skill*.csv.

library(Rceattle)   # dev-DSEM, >= 5.57.0.9002
source("Setup environmental data.R")   # envdata: the covariates the SEMs read
library(dplyr)
dir.create("Results", showWarnings = FALSE)


# Settings ----

# Peel DEPTHS, not a count: the 3- to 7-year peels. Recruitment in the last two
# years is already well estimated, so peeling only 1-2 years back barely moves
# it and the two rules have nothing to disagree about.
skill_peels <- 3:7

# Models fitted with phase = FALSE. retrospective() defaults to TRUE and a fit
# does not record what it used, so without this a peel is phased when its parent
# was not. Keep in step with the fitting script.
unphased <- paste("Pcod", c("iid", "direct", "full", "tran", "prey", "hab"))


# The fitted models ----

model_objects <- c(
  "ATF iid"      = "atf_iid_mod",   "ATF direct"     = "atf_direct_mod",
  "ATF full"     = "atf_full_mod",  "ATF tran"       = "atf_sem_tran",
  "ATF prey"     = "atf_sem_prey",  "ATF hab"        = "atf_sem_hab",
  "NORK iid"     = "nork_iid_mod",  "NORK direct"    = "nork_direct_mod",
  "NORK full"    = "nork_full_mod", "NORK tran"      = "nork_sem_tran",
  "NORK prey"    = "nork_sem_prey", "NORK hab"       = "nork_sem_hab",
  "Pollock iid"  = "pk_iid_mod",    "Pollock direct" = "pk_direct_mod",
  "Pollock full" = "pk_full_mod",   "Pollock tran"   = "pk_sem_tran",
  "Pollock prey" = "pk_sem_prey",   "Pollock hab"    = "pk_sem_hab",
  "Pcod iid"     = "cod_iid_mod",   "Pcod direct"    = "cod_direct_mod",
  "Pcod full"    = "cod_full_mod",  "Pcod tran"      = "cod_sem_tran",
  "Pcod prey"    = "cod_sem_prey",  "Pcod hab"       = "cod_sem_hab")

for (obj in model_objects) {
  f <- file.path("Models", paste0(obj, ".Rdata"))
  if (file.exists(f)) load(f)
}
fitted <- vapply(model_objects, exists, logical(1))
if (any(!fitted)) {
  message("Not fitted, skipped: ", paste(names(model_objects)[!fitted], collapse = ", "))
}
skill_models <- lapply(model_objects[fitted], get)


# Score every model under both rules ----

# One retrospective per rule, as ?hindcast_skill requires. The two differ only
# because every model is fitted with proj_mean_rec = FALSE.
#
# WHICH columns to rescale, per model. env_data holds covariates AND, for cod,
# the SS3 selectivity design matrix as 0/1 dummies. Standardizing a design
# column scores the peel's warm-started coefficient against a column it was not
# fitted on -- on cod that is 67109 against 2050 at the peel's start, and the
# fit then dies. So name the covariates: everything no linkage reads as design.
# The covariates are the ones joined from `envdata` in the fitting script; a
# stock's own original columns and cod's design matrix are not in it.
rescale_cols <- function(m) {
  intersect(setdiff(names(m$data_list$env_data), "Year"),
            setdiff(names(envdata), "Year"))
}

# getsd = FALSE is required, not an optimisation. retrospective() inherits
# getsd from the parent fit, and the cod fits return standard errors, so each
# peel would compute a full sdreport -- ~1.5 GB per worker, after which the
# parallel peels die with "NA/NaN gradient evaluation" and fall back to running
# sequentially. MASE reads point estimates only, so that work is pure waste.
#
# Rescaling is NOT optional. Under family = "fixed" the covariate columns
# of the DSEM state ARE the environmental data, and a peel warm-started from the
# parent would inherit them for years AFTER the peel -- handing the covariate
# models the future. Rescaling restandardizes on the peel's own years.
#
# Each model is saved as it finishes, so an interrupted run resumes. Delete
# Results/forecast_skill.Rdata to recompute.
skill <- NULL
if (file.exists("Results/forecast_skill.Rdata")) load("Results/forecast_skill.Rdata")

for (nm in setdiff(names(skill_models), skill$model)) {
  rows <- lapply(c("model", "mean"), function(rule) {
    hs <- try(hindcast_skill(skill_models[[nm]], peels = skill_peels,
                             forecast_rec = rule,
                             rescale = rescale_cols(skill_models[[nm]]),
                             fit_control = fit_control(phase = !nm %in% unphased,
                                                       getsd = FALSE)),
              silent = TRUE)
    if (inherits(hs, "try-error")) {
      message("FAILED: ", nm, " (", rule, ") -- ",
              conditionMessage(attr(hs, "condition")))
      return(NULL)
    }
    # Squared error beside hindcast_skill()'s absolute error, from the same
    # peels. Both score against `reference`: what the full-time-series fit says
    # that year's recruitment (or biomass, or SSB) was. "mse" is mean squared
    # error here, not Management Strategy Evaluation.
    squared <- hs$by_year %>%
      group_by(Object, species, `Forecast year`) %>%
      summarise(mse_forecast = mean((forecast - reference)^2, na.rm = TRUE),
                mse_naive    = mean((naive    - reference)^2, na.rm = TRUE),
                .groups = "drop") %>%
      mutate(rmsse = sqrt(mse_forecast / mse_naive))

    cbind(model = nm, rule = rule,
          merge(hs$mase, squared, by = c("Object", "species", "Forecast year")))
  })

  # Both rules or neither: one rule alone has nothing to compare against.
  if (any(vapply(rows, is.null, logical(1)))) next
  skill <- rbind(skill, do.call(rbind, rows))
  save(skill, file = "Results/forecast_skill.Rdata")
  message("done: ", nm)
}


# Compare the two rules ----

# Relabelled "dsem"/"mean" so the pivot does not collide with the model column.
# `ratio` below 1 means the model's own forecast beat mean recruitment. It is
# NOT independent of MASE: `forecast_rec` does not touch the peel's hindcast
# fit, so `mae_naive` is bit-identical between the rules and `ratio` equals
# mase_dsem / mase_mean to 9e-16. Lead with `mase_dsem`: the ratio carries the
# level gap between the two projection rules, and on that scale the covariate-
# free `iid` submodel tops the ranking on stocks it cannot beat on MASE.
paired <- names(which(tapply(skill$rule, skill$model,
                             function(r) length(unique(r))) == 2L))

skill_cmp <- skill %>%
  filter(model %in% paired) %>%
  mutate(rule = ifelse(rule == "model", "dsem", "mean")) %>%
  select(model, rule, Object, `Forecast year`, species,
         mase, rmsse, mae_forecast, mse_forecast) %>%
  tidyr::pivot_wider(names_from = rule,
                     values_from = c(mase, rmsse, mae_forecast, mse_forecast)) %>%
  mutate(stock     = sub(" .*", "", model),
         submodel  = sub("^[^ ]+ ", "", model),
         ratio     = mae_forecast_dsem / mae_forecast_mean,
         ratio_mse = mse_forecast_dsem / mse_forecast_mean)

write.csv(skill_cmp, "Results/forecast_skill.csv", row.names = FALSE)


# By forecast horizon ----

# Recruitment shows it first; SSB is what it propagates into. At horizon 1 the
# SSB ratio should be ~1 -- that year's recruits are not yet mature -- which is
# a check that the two rules are being told apart at all.
skill_by_horizon <- skill_cmp %>%
  group_by(Object, `Forecast year`) %>%
  summarise(n                = sum(is.finite(ratio)),
            median_ratio     = median(ratio, na.rm = TRUE),
            median_ratio_mse = median(ratio_mse, na.rm = TRUE),
            dsem_better      = sum(ratio < 1, na.rm = TRUE), .groups = "drop")

write.csv(skill_by_horizon, "Results/forecast_skill_by_horizon.csv", row.names = FALSE)
print(as.data.frame(skill_by_horizon))


# By stock and submodel ----

# READ MASE WITH CARE, AND NOT ONLY FOR COD.
#
# MASE > 1 is the norm here, not a cod anomaly: the median exceeds 1 for 18 of
# 24 models on SSB and 20 of 24 on biomass. On recruitment only 7 of 24 do, and
# six of those are cod.
#
# Cod's six are NOT a peel artefact, which an earlier version of this comment
# claimed. Cod recruitment has sat at 0.32-0.68 of its mean level since 2017,
# so any mean-reverting forecast overshoots, and the peel's last estimated
# year-class sits closer to the truth than the mean does. That is a real result
# about forecasting a declining stock, not a defect. Pinning M removes 84% of
# cod's peel scale drift and leaves the short-horizon MASE WORSE, which is the
# test that separates the two explanations.
#
# Cod's peels do drift in scale, separately and for a known reason: cod is the
# only one of the four estimating M, cor(log R0, log_M1) = 0.94 in the parent,
# and each peel slides up that ridge -- R0 1.55x the parent at a 3-year peel,
# 2.19x at 7 years. Pollock (307 free parameters, more than cod) holds to
# 1.03x/0.90x, so it is not model size. It is the R0-M confound, not imprecise
# R0: NORK's R0 is LESS precisely determined than cod's and NORK is stable.
#
# Two limits on what any of these numbers can show. `reference = "model"`
# scores each peel against its own parent, so this measures self-consistency
# rather than accuracy -- and for ATF and NORK the scored reference is nearly
# constant (CV 0.07 and 0.13, against cod 0.39 and pollock 0.77), so their good
# MASE partly reflects an easy target. The MASE denominator also varies 12-160x
# across ATF submodels, which is why its ranking does not track raw forecast
# error. `reference = "observed"` is available for all four stocks (none uses
# analytical catchability) and is the only variant not scored against the model
# itself.

skill_by_submodel <- skill_cmp %>%
  filter(Object == "R") %>%
  group_by(stock, submodel) %>%
  summarise(n          = sum(is.finite(ratio)),
            ratio      = median(ratio, na.rm = TRUE),
            ratio_mse  = median(ratio_mse, na.rm = TRUE),
            mase_dsem  = median(mase_dsem, na.rm = TRUE),
            rmsse_dsem = median(rmsse_dsem, na.rm = TRUE), .groups = "drop")

write.csv(skill_by_submodel, "Results/forecast_skill_by_submodel.csv", row.names = FALSE)
print(as.data.frame(skill_by_submodel))
