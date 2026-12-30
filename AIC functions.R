# Conditional AIC for the single-species DSEM models
# given the estimated random effects: recruitment, initial
# abundance, and missing covariate values.
#
# Based on equation 6 of Zheng, Cadigan, and Thorson (2026)
# https://doi.org/10.1080/00949655.2026.2736799
#
# AIC() includes the prior on sigmaR; conditional_AIC() does not. Both are only
# comparable among models fit to the same data.


# Precision matrix of the SEM for a given set of path coefficients ----
sem_precision <- function(beta, parts) {
  sem <- parts$sem
  n_years <- parts$n_years
  n <- n_years * length(parts$variables)
  paths <- matrix(0, n, n)     # one-headed arrows (->)
  variation <- matrix(0, n, n) # two-headed arrows (<->)

  for (i in seq_len(nrow(sem))) {
    parameter <- as.integer(sem$parameter[i]) # 0 = fixed at its start value
    value <- if (parameter > 0) beta[parameter] else as.numeric(sem$start[i])
    lag <- as.integer(sem$lag[i])
    year <- (1 + lag):n_years
    to   <- (match(sem$second[i], parts$variables) - 1) * n_years + year
    from <- (match(sem$first[i], parts$variables) - 1) * n_years + year - lag
    if (sem$direction[i] == 1) {
      paths[cbind(to, from)] <- paths[cbind(to, from)] + value
    } else {
      variation[cbind(to, from)] <- value
    }
  }

  I_minus_paths <- diag(n) - paths
  t(I_minus_paths) %*% solve(variation %*% t(variation)) %*% I_minus_paths
}


# Conditional AIC ----
# cAIC = 2 * (conditional NLL) + 2 * df
# df is the effective number of parameters used to fit the assessment data. It
# counts fixed effects, random effects, and SEM parameters, each by how much the
# assessment data inform them. Two parts are also reported:
#   EDF:    random effects. Near 0 if they are set by the SEM, near their number
#           if they are set by the assessment data
#   SEM_df: cost of estimating the SEM parameters rather than knowing them. They
#           affect the assessment data only through recruitment, so they cost
#           little when the data already determine recruitment
conditional_AIC <- function(model) {
  data <- model$obj$env$data
  map <- model$map$mapList$dsem_x_tj  # one row per year, one column per variable
  recruitment <- data$rec_dev_col + 1 # column of the recruitment deviations
  parts <- list(sem = as.data.frame(model$dsem$sem_full),
                variables = colnames(model$dsem$tmb_inputs$data$y_tj),
                n_years = nrow(map))
  estimated <- which(!is.na(map))     # recruitment and missing covariates
  precision <- as.matrix(model$quantities$dsem_Q)

  # Assumes one species and covariates fixed at their observed values
  stopifnot(length(recruitment) == 1, all(data$dsem_familycode_j == 0))

  quantities <- model$quantities
  estimates <- model$obj$env$last.par.best
  par_names <- names(estimates)

  # Position of each type of parameter
  random   <- model$obj$env$random
  states   <- which(par_names == "dsem_x_tj") # recruitment and missing covariates
  init_dev <- which(par_names == "init_dev")
  sem_pars <- setdiff(grep("^dsem_", par_names), states)
  beta     <- which(par_names == "dsem_beta_z")
  stopifnot(setequal(random, c(states, init_dev)))

  # * Conditional NLL: leave out the densities of the random effects ----
  # The DSEM row also holds the prior on sigmaR, so that is left out too
  nll <- quantities$jnll_comp
  random_rows <- c("DSEM", "Initial abundance deviates")
  conditional_nll <- sum(nll) - sum(nll[random_rows, ])

  # * Precision matrices ----
  # Of all parameters, given the assessment data and the SEM
  joint_precision <- as.matrix(model$sdrep$jointPrecision)

  # Of the random effects, given the SEM only
  random_precision <- matrix(0, length(estimates), length(estimates))
  random_precision[states, states] <- precision[estimated, estimated]
  diag(random_precision)[init_dev] <- 1 / quantities$R_sd[1]^2

  # * EDF of the random effects ----
  EDF <- length(random) - sum(diag(solve(joint_precision[random, random],
                                         random_precision[random, random])))

  # * Cost of the SEM parameters ----
  # Recruitment deviations are bias corrected: SEM state - variance / 2. The
  # variance depends on the SEM parameters, so rewrite the joint precision in
  # terms of the bias-corrected deviations that the assessment uses.
  recruitment_rows <- (recruitment - 1) * parts$n_years + seq_len(parts$n_years)
  is_recruitment <- match(recruitment_rows, estimated)
  recruitment_variance <- function(beta) {
    Q <- sem_precision(beta, parts)
    diag(solve(Q[estimated, estimated]))[is_recruitment]
  }
  # Check that the SEM rebuilt here matches the fitted model
  stopifnot(all.equal(sem_precision(estimates[beta], parts), precision,
                      check.attributes = FALSE))

  transform <- diag(length(estimates))
  if (data$bias_adjust_proc > 0) {
    for (i in seq_along(beta)) { # numerical derivative for each SEM parameter
      step <- replace(numeric(length(beta)), i, 1e-5)
      derivative <- (recruitment_variance(estimates[beta] + step) -
                       recruitment_variance(estimates[beta] - step)) / 2e-5
      transform[states[is_recruitment], beta[i]] <- derivative / 2
    }
  }
  joint_precision <- t(transform) %*% joint_precision %*% transform

  # Information from the assessment data only. There is none on the SEM
  # parameters, once recruitment is known.
  data_information <- joint_precision - random_precision
  data_information[sem_pars, ] <- 0
  data_information[, sem_pars] <- 0

  # Degrees of freedom with the SEM parameters estimated, and with them known
  df <- sum(solve(joint_precision) * data_information)
  df_known <- sum(solve(joint_precision[-sem_pars, -sem_pars]) *
                    data_information[-sem_pars, -sem_pars])

  data.frame(cAIC = 2 * conditional_nll + 2 * df,
             df = df,
             EDF = EDF,
             SEM_df = df - df_known)
}
