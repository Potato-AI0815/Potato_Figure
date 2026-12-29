## ---------------------------------------------------------------------------
## Shared inference-guard helpers.
## scripts/single_cell_audit.R sources this file too, so both auditors apply
## the same vocabularies and the same pairing/test semantics. Matching is
## exact-token or word-boundary based — never broad substring matching — so
## e.g. "unpaired t-test" must not satisfy a "paired t" pattern.
## ---------------------------------------------------------------------------

## Pseudoreplication-prone statistical units (exact token, English + Chinese).
audit_pseudo_units <- c(
  "cell", "cells", "roi", "rois", "field", "fields", "view", "views",
  "image", "images", "section", "sections", "pixel", "pixels",
  "nucleus", "nuclei",
  "视野", "细胞", "切片", "像素", "核", "细胞核", "感兴趣区"
)

## Declared pairing vocabulary shared by both auditors.
audit_valid_pairing <- c("paired", "unpaired", "not_applicable")

audit_normalize_token <- function(x) {
  tolower(trimws(as.character(x)))
}

audit_is_pseudo_unit <- function(unit) {
  audit_normalize_token(unit) %in% audit_pseudo_units
}

## TRUE where n is not a positive finite integer (blank, NA, <= 0, Inf, fractional).
audit_n_invalid <- function(n_raw) {
  n_num <- suppressWarnings(as.numeric(trimws(as.character(n_raw))))
  is.na(n_num) | !is.finite(n_num) | n_num <= 0 | n_num != floor(n_num)
}

## Boundary-aware test-family markers.
audit_test_has_unpaired_marker <- function(test) {
  test <- audit_normalize_token(test)
  grepl("(^|[^[:alpha:]])unpaired([^[:alpha:]]|$)", test) ||
    grepl("(^|[^[:alpha:]])independent([^[:alpha:]]|$)", test) ||
    grepl("rank[ -]?sum|mann[ -]?whitney|welch", test)
}

audit_test_has_paired_marker <- function(test) {
  test <- audit_normalize_token(test)
  grepl("(^|[^[:alpha:]])paired[ -]?t([ -]?test)?([^[:alpha:]]|$)", test) ||
    grepl("(^|[^[:alpha:]])paired[ -]?test([^[:alpha:]]|$)", test) ||
    grepl("signed[ -]?rank", test)
}

## "" when the declared pairing and test are consistent or undetermined;
## otherwise a contradiction label for the caller to report.
audit_pairing_test_contradiction <- function(pairing, test) {
  pair <- audit_normalize_token(pairing)
  if (pair == "paired" && audit_test_has_unpaired_marker(test)) {
    return("paired_design_with_unpaired_test")
  }
  if (pair == "unpaired" && audit_test_has_paired_marker(test)) {
    return("unpaired_design_with_paired_test")
  }
  ""
}

run_scientific_audit <- function(directory) {
  checks <- list()
  add <- function(...) checks[[length(checks) + 1]] <<- new_check(...)
  manifest_path <- file.path(directory, "figure_manifest.tsv")
  required <- c(
    "panel", "script", "source_data", "statistical_unit", "n", "pairing",
    "transformation", "statistical_test", "multiplicity_applicable",
    "multiplicity_method", "hypothesis_family", "output_file"
  )

  if (!file.exists(manifest_path)) {
    add("manifest_existence", "FAIL", "figure_manifest.tsv is missing",
        "Create the panel-level manifest before scientific audit.")
    return(checks)
  }

  manifest <- tryCatch(read_manifest(manifest_path), error = function(e) e)
  if (inherits(manifest, "error")) {
    add("manifest_schema", "FAIL", paste("Cannot read manifest:", manifest$message))
    return(checks)
  }
  missing_columns <- setdiff(required, names(manifest))
  if (length(missing_columns)) {
    add("manifest_schema", "FAIL",
        paste("Missing columns:", paste(missing_columns, collapse = ", ")))
    return(checks)
  }
  if (!nrow(manifest)) {
    add("manifest_schema", "FAIL", "Manifest has no panel rows")
    return(checks)
  }
  add("manifest_schema", "PASS", sprintf("Schema complete for %d panel row(s)", nrow(manifest)))

  panels <- trimws(manifest$panel)
  if (any(!nzchar(panels)) || anyDuplicated(panels)) {
    add("panel_identity", "FAIL", "Panel identifiers are blank or duplicated",
        "Use one stable, unique panel identifier per row.")
  } else {
    add("panel_identity", "PASS", "Panel identifiers are present and unique")
  }

  units <- audit_normalize_token(manifest$statistical_unit)
  bad <- unique(units[vapply(units, audit_is_pseudo_unit, logical(1))])
  if (length(bad)) {
    add("statistical_unit", "FAIL",
        paste("Pseudoreplication-prone inferential unit:", paste(bad, collapse = ", ")),
        "Use the independent biological unit (for example patient, animal, donor, or experiment).")
  } else if (any(!nzchar(units))) {
    add("statistical_unit", "FAIL", "One or more panels lack a statistical unit")
  } else {
    add("statistical_unit", "PASS", paste("Declared:", paste(unique(manifest$statistical_unit), collapse = ", ")))
  }

  if (any(audit_n_invalid(manifest$n))) {
    add("n", "FAIL", "Every panel must declare a positive finite integer independent-sample n",
        "Do not use cell counts, fractions, or placeholders as biological n.")
  } else {
    add("n", "PASS", "All panels declare a positive finite integer independent-sample n")
  }

  pairing <- audit_normalize_token(manifest$pairing)
  if (any(!pairing %in% audit_valid_pairing)) {
    add("pairing", "FAIL", "pairing must be paired, unpaired, or not_applicable")
  } else {
    add("pairing", "PASS", paste("Declared:", paste(unique(pairing), collapse = ", ")))
  }

  test_names <- trimws(manifest$statistical_test)
  if (any(!nzchar(test_names) | toupper(test_names) == "NA")) {
    add("statistical_test", "FAIL", "One or more panels lack a statistical-test declaration")
  } else {
    add("statistical_test", "PASS", "All panels declare the statistical test or descriptive status")
  }

  ## Explicit design contradictions are audited; complex models remain human-review items.
  ## Boundary-aware shared matcher: "unpaired t-test" is not a paired test.
  mismatch <- character()
  for (i in seq_len(nrow(manifest))) {
    contradiction <- audit_pairing_test_contradiction(pairing[i], test_names[i])
    if (contradiction == "paired_design_with_unpaired_test") {
      mismatch <- c(mismatch, paste0(panels[i], ": paired + ", manifest$statistical_test[i]))
    }
    if (contradiction == "unpaired_design_with_paired_test") {
      mismatch <- c(mismatch, paste0(panels[i], ": unpaired + ", manifest$statistical_test[i]))
    }
  }
  if (length(mismatch)) {
    add("pairing_test_consistency", "FAIL",
        paste("Explicit pairing/test contradiction:", paste(mismatch, collapse = "; ")),
        "Align the statistical test with the declared paired or unpaired design.")
  } else {
    add("pairing_test_consistency", "PASS",
        "No explicit paired/unpaired versus test contradiction detected")
  }

  multiplicity <- tolower(trimws(manifest$multiplicity_applicable))
  if (any(!multiplicity %in% c("yes", "no"))) {
    add("multiplicity_applicable", "FAIL", "multiplicity_applicable must be yes or no")
  } else {
    add("multiplicity_applicable", "PASS", "Multiplicity applicability is explicitly declared")
  }
  requires_method <- multiplicity == "yes"
  methods <- trimws(manifest$multiplicity_method)
  missing_method <- requires_method & (!nzchar(methods) | toupper(methods) %in% c("NA", "NONE"))
  if (any(missing_method)) {
    add("multiplicity_method", "FAIL",
        paste("Method missing for panel(s):", paste(panels[missing_method], collapse = ", ")),
        "Declare the prespecified adjustment method for the stated hypothesis family.")
  } else {
    add("multiplicity_method", "PASS", "Multiplicity method is present wherever applicable")
  }
  families <- trimws(manifest$hypothesis_family)
  if (any(!nzchar(families) | toupper(families) == "NA")) {
    add("hypothesis_family", "FAIL", "Every panel must identify its hypothesis family")
  } else {
    add("hypothesis_family", "PASS", "Hypothesis families are declared")
  }

  missing_sources <- character()
  for (i in seq_len(nrow(manifest))) {
    files <- split_values(manifest$source_data[i])
    if (!length(files)) missing_sources <- c(missing_sources, paste0(panels[i], ":<blank>"))
    for (file in files) {
      if (!file.exists(file.path(directory, file))) missing_sources <- c(missing_sources, paste0(panels[i], ":", file))
    }
  }
  if (length(missing_sources)) {
    add("source_data", "FAIL", paste("Missing:", paste(unique(missing_sources), collapse = ", ")),
        "Provide panel-level Source Data using stable relative paths.")
  } else {
    add("source_data", "PASS", "All declared Source Data files exist")
  }

  missing_scripts <- character()
  for (i in seq_len(nrow(manifest))) {
    script <- trimws(manifest$script[i])
    if (!nzchar(script) || !file.exists(file.path(directory, script))) missing_scripts <- c(missing_scripts, panels[i])
  }
  if (length(missing_scripts)) {
    add("script_provenance", "FAIL", paste("Missing script for panel(s):", paste(missing_scripts, collapse = ", ")))
  } else {
    add("script_provenance", "PASS", "All panel scripts exist")
  }

  outputs <- trimws(manifest$output_file)
  missing_output <- !nzchar(outputs) | !file.exists(file.path(directory, outputs))
  if (any(missing_output)) {
    add("output_file", "FAIL", paste("Primary output missing for panel(s):", paste(panels[missing_output], collapse = ", ")))
  } else {
    add("output_file", "PASS", "Every panel maps to an existing primary output")
  }
  duplicate_map <- table(outputs)
  partially_shared <- length(duplicate_map) > 1 && any(duplicate_map > 1)
  if (partially_shared) {
    add("panel_output_relationship", "WARNING",
        "Only a subset of panels shares an output file; confirm this is intentional")
  } else if (length(duplicate_map) == 1 && nrow(manifest) > 1) {
    add("panel_output_relationship", "PASS", "All panels intentionally map to one figure-level output")
  } else {
    add("panel_output_relationship", "PASS", "Panels map to distinct outputs")
  }
  checks
}
