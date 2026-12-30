# Write the results as Tables 2 to 7 of the manuscript
#
# Table 2:      model selection (AIC and recruitment variance)
# Table 3:      recruitment forecasts from the best model of each stock
# Tables 4 - 7: links in the best model of each stock
#
# Run after "Rceattle DSEM models.R" and "Rceattle DSEM forecast skill.R".
# Tables are saved to "Results/Manuscript tables.docx", to paste into the manuscript.

# Load packages ----
library(dplyr)
library(flextable)
library(officer)


# Settings ----
# The best model of each stock has the lowest value of this column:
#   "AIC":      marginal AIC
#   "link_AIC": AIC minus the AIC of the same model without links to recruitment
#   "cAIC":     conditional AIC
best_by <- "AIC"

# Stocks, in the order of the manuscript
stocks <- data.frame(
  Species = c("Cod", "Pollock", "ATF", "NORK"),       # name in the AIC results
  skill   = c("Pcod", "Pollock", "ATF", "NORK"),      # name in the forecast results
  file    = c("cod", "pk", "atf", "nork"),            # name in the results files
  Stock   = c("Pacific cod", "Walleye pollock", "Arrowtooth flounder", "Northern rockfish"),
  recdevs = c("Cod recdevs", "Pollock recdevs", "Arrowtooth flounder recdevs",
              "Northern rockfish recdevs"),
  # Recruitment units per million fish. Weights are in kg, so recruitment is in
  # thousands, except for rockfish: weights are in g, so recruitment is in millions.
  per_million = c(1000, 1000, 1000, 1))

# Models: name in the AIC results = name in the manuscript
model_names <- c("IID" = "IID", "Direct DSEM" = "Direct", "Full DSEM" = "Full",
                 "Transport" = "Transport", "Prey" = "Prey", "Habitat" = "Habitat")

# Name in the forecast results
skill_names <- c("IID" = "iid", "Direct" = "direct", "Full" = "full",
                 "Transport" = "tran", "Prey" = "prey", "Habitat" = "hab")


# Load results ----
AIC_table <- read.csv("Results/AIC_comparison.csv")
forecast_skill <- read.csv("Results/forecast_skill.csv", check.names = FALSE)

coefficients <- lapply(stocks$file, function(file) {
  read.csv(paste0("Results/Initial_DSEM_", file, ".csv"))
}) %>%
  bind_rows()


# Table 2: model selection ----
rec_sd <- distinct(coefficients, Species, Model, Rec_sd)

model_selection <- AIC_table %>%
  left_join(rec_sd, by = c("Species", "Model")) %>%
  left_join(stocks, by = "Species") %>%
  mutate(Model = model_names[Model],
         variance = Rec_sd^2) %>%
  group_by(Stock) %>%
  mutate(delta_variance = variance[Model == "IID"] - variance, # > 0: less than IID
         reduction = delta_variance / variance[Model == "IID"],
         best = .data[[best_by]] == min(.data[[best_by]])) %>%
  ungroup() %>%
  arrange(match(Stock, stocks$Stock), match(Model, model_names))

best_models <- filter(model_selection, best)

table2 <- model_selection %>%
  select(Stock, Model, AIC, deltaAIC, link_AIC, cAIC, deltacAIC,
         variance, delta_variance, reduction) %>%
  mutate(across(c(delta_variance, reduction), ~ round(.x, 3) + 0)) # + 0 avoids "-0.000"


# Table 3: recruitment forecasts ----
# Error (RMSE) of 1-year-ahead recruitment forecasts, in millions of fish, from
# the model and from assuming mean recruitment.
table3 <- best_models %>%
  mutate(submodel = skill_names[Model]) %>%
  left_join(filter(forecast_skill, Object == "R", `Forecast year` == 1),
            by = c("skill" = "stock", "submodel")) %>%
  mutate(RMSE_model = sqrt(mse_forecast_dsem) / per_million,
         RMSE_mean  = sqrt(mse_forecast_mean) / per_million,
         Improved   = ifelse(RMSE_model < RMSE_mean, "Yes", "No")) %>%
  select(Stock, Model, RMSE_model, RMSE_mean, Improved)


# Tables 4 to 7: links in the best model ----
# Links are the paths (->) between two different variables. This leaves out the
# variances and the effect of each variable on itself the next year.
get_links <- function(species) {
  best_model <- filter(best_models, Species == species)

  coefficients %>%
    filter(Species == species,
           model_names[Model] == best_model$Model,
           direction == 1,
           first != second) %>%
    mutate(across(c(first, second), ~ gsub("_", " ", .x)),
           second = sub("recdevs1", best_model$recdevs, second)) %>%
    select(first, second, lag, Estimate, Std_Error, z_value, p_value)
}

link_tables <- lapply(stocks$Species, get_links)
names(link_tables) <- stocks$Stock


# Format tables ----
# Layout shared by all tables
format_table <- function(table) {
  table %>%
    font(fontname = "Times New Roman", part = "all") %>%
    fontsize(size = 9, part = "all") %>%
    bold(part = "header") %>%
    theme_booktabs(bold_header = TRUE) %>%
    padding(padding.top = 1, padding.bottom = 1, padding.left = 4, padding.right = 4, part = "all") %>%
    set_table_properties(layout = "autofit", width = 1)
}

# * Table 2 ----
# Bold the best value of each stock: the lowest AICs and variance
is_best <- function(column) {
  ave(model_selection[[column]], model_selection$Stock,
      FUN = function(x) x == min(x)) == 1
}

last_rows <- cumsum(table(factor(table2$Stock, stocks$Stock)))

flex2 <- table2 %>%
  mutate(Stock = ifelse(duplicated(Stock), "", Stock)) %>%
  flextable() %>%
  set_header_labels(deltaAIC = "ΔAIC", link_AIC = "ΔAIC vs. no links",
                    deltacAIC = "ΔcAIC", variance = "Recruit. variance",
                    delta_variance = "ΔRecruit. variance",
                    reduction = "Relative reduction in recruit. variance") %>%
  colformat_double(j = c("AIC", "deltaAIC", "link_AIC", "cAIC", "deltacAIC"),
                   digits = 1, big.mark = "") %>%
  colformat_double(j = c("variance", "delta_variance", "reduction"), digits = 3) %>%
  format_table() %>%
  bold(i = which(model_selection$best), j = "Model") %>%
  bold(i = which(is_best("AIC")), j = c("AIC", "deltaAIC")) %>%
  bold(i = which(is_best("link_AIC")), j = "link_AIC") %>%
  bold(i = which(is_best("cAIC")), j = c("cAIC", "deltacAIC")) %>%
  bold(i = which(is_best("variance")),
       j = c("variance", "delta_variance", "reduction")) %>%
  hline(i = last_rows, border = fp_border(color = "grey"))

# * Table 3 ----
flex3 <- flextable(table3) %>%
  set_header_labels(RMSE_model = "RMSE, model forecast (millions)",
                    RMSE_mean = "RMSE, mean recruitment (millions)",
                    Improved = "Improved recruitment forecast") %>%
  colformat_double(digits = 1) %>%
  format_table()

# * Tables 4 to 7 ----
format_links <- function(links) {
  flextable(links) %>%
    set_header_labels(first = "Link origin", second = "Link end", lag = "Lag",
                      Std_Error = "Std Error", z_value = "Z value",
                      p_value = "P value") %>%
    colformat_double(j = c("Estimate", "Std_Error", "z_value", "p_value"), digits = 3) %>%
    set_formatter(p_value = function(p) ifelse(p < 0.001, "<0.001", sprintf("%.3f", p))) %>%
    format_table() %>%
    bold(i = which(links$p_value < 0.05), j = "p_value")
}


# Captions ----
caption2 <- paste(
  "Table 2. Model selection results comparing the IID, Direct, Full, Transport, Prey,",
  "and Habitat models for Pacific cod, walleye pollock, arrowtooth flounder, and",
  "northern rockfish. The metrics include the marginal Akaike Information Criterion",
  "(AIC), the difference between AIC and the lowest AIC value (ΔAIC), the difference",
  "between AIC and the AIC of the same model without links to recruitment (ΔAIC vs.",
  "no links; negative values support the links), the conditional AIC (cAIC), the difference",
  "between cAIC and the lowest cAIC value (ΔcAIC), the variance of recruitment",
  "deviations, the difference in this variance between the IID model and each model, and",
  "the relative reduction in this variance. Bolded values represent the best values",
  "for each stock.")

caption3 <- paste(
  "Table 3. Results of recruitment forecasts using the best fit alternative models.",
  "Root mean squared error (RMSE) is for 1-year-ahead forecasts of recruitment,",
  "compared to recruitment estimated by the same model fit to all years.")

link_captions <- paste0(
  "Table ", 4:7, ". Results of the ",
  tolower(best_models$Model), " model for ",
  c("Pacific cod", "walleye pollock", "arrowtooth flounder", "northern rockfish"),
  ", including the links (origin and end), time lag of each link (lag, years), the",
  " parameter estimate, standard error, z value, and significance of each relationship.",
  " P values < 0.05 are bolded.")


# Save tables ----
# Landscape page, so that Table 2 fits
landscape <- prop_section(
  page_size = page_size(orient = "landscape"),
  page_margins = page_mar(top = 0.75, bottom = 0.75, left = 0.75, right = 0.75))

document <- read_docx() %>%
  body_set_default_section(landscape) %>%
  body_add_par(caption2) %>%
  body_add_flextable(flex2) %>%
  body_add_break() %>%
  body_add_par(caption3) %>%
  body_add_flextable(flex3)

for (i in seq_along(link_tables)) {
  document <- document %>%
    body_add_break() %>%
    body_add_par(link_captions[i]) %>%
    body_add_flextable(format_links(link_tables[[i]]))
}

print(document, target = "Results/Manuscript tables.docx")
