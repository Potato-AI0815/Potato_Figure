#!/usr/bin/env Rscript
## tests/test_inference_guards.R — regression tests for the inference guards
## shared by scripts/lib/scientific_audit_core.R and scripts/single_cell_audit.R.
##
## Coverage:
##   1. Pairing/test semantics are boundary-aware: "unpaired t-test" is NOT a
##      paired test (regression: single_cell_audit.R used to FAIL it via the
##      substring "paired t"), while true contradictions (paired design +
##      unpaired/Mann-Whitney/Welch/rank-sum test; unpaired design + paired t /
##      signed-rank test) are still rejected by BOTH auditors.
##   2. n must be a positive finite integer in BOTH auditors (2.5, Inf, 0,
##      negative, text, blank rejected; 6 and 6.0 accepted).
##   3. Pseudoreplication-prone statistical units are rejected in BOTH auditors
##      with one shared exact-token vocabulary (EN + ZH: cell/细胞, field/视野,
##      pixel/像素, nucleus/核, ROI, ...); legal units (patient, mouse, sample)
##      still pass — no broad substring kills.
##   4. Missing/invalid pairing and empty manifests are rejected in BOTH.
##   5. Legal descriptive declarations (pairing=not_applicable,
##      statistical_test=descriptive/UMAP) still pass.
##
## single_cell_audit.R is exercised as a real subprocess through its CLI
## (--json contract, exit codes). scientific_audit_core.R is exercised through
## its real entry point run_scientific_audit() after sourcing the library,
## exactly as its callers do. Fixtures are synthetic and written inside
## a per-test temporary directory, which is removed when the test exits.
##
## Run: Rscript tests/test_inference_guards.R

script_arg <- sub("^--file=", "", commandArgs(FALSE)[grepl("^--file=", commandArgs(FALSE))][1])
args <- commandArgs(trailingOnly = TRUE)
repo <- normalizePath(if (length(args)) args[1] else file.path(dirname(script_arg), ".."),
                      mustWork = TRUE)

source(file.path(repo, "scripts", "lib", "qa_common.R"))
source(file.path(repo, "scripts", "lib", "scientific_audit_core.R"))

## By default, use the same R installation as the current process.
resolve_r_runner <- function() {
  binary <- if (.Platform$OS.type == "windows") "Rscript.exe" else "Rscript"
  Sys.getenv("R_SCRIPT", unset = file.path(R.home("bin"), binary))
}

main <- function() {
  r_runner <- resolve_r_runner()
  sc_script <- file.path(repo, "scripts", "single_cell_audit.R")
  work <- tempfile("inference_guards_")
  dir.create(work, recursive = TRUE, showWarnings = FALSE)
  on.exit(unlink(work, recursive = TRUE, force = TRUE), add = TRUE)

  n_pass <- 0L
  n_fail <- 0L
  failures <- character()
  check <- function(desc, cond) {
    if (isTRUE(cond)) {
      n_pass <<- n_pass + 1L
      cat(sprintf("ok   %s\n", desc))
    } else {
      n_fail <<- n_fail + 1L
      failures <<- c(failures, desc)
      cat(sprintf("FAIL %s\n", desc))
    }
  }

  cols <- c("panel", "script", "source_data", "statistical_unit", "n", "pairing",
            "transformation", "statistical_test", "multiplicity_applicable",
            "multiplicity_method", "hypothesis_family", "output_file")

  base_row <- function(panel = "a", script = NULL, source_data = NULL, output_file = NULL, ...) {
    row <- list(
      panel = panel,
      script = if (is.null(script)) paste0("plot_", panel, ".R") else script,
      source_data = if (is.null(source_data)) paste0("src_", panel, ".csv") else source_data,
      statistical_unit = "mouse", n = "6", pairing = "unpaired",
      transformation = "none", statistical_test = "unpaired t-test",
      multiplicity_applicable = "no", multiplicity_method = "NA",
      hypothesis_family = paste0("family_", panel),
      output_file = if (is.null(output_file)) paste0("out_", panel, ".png") else output_file)
    dots <- list(...)
    for (nm in names(dots)) row[[nm]] <- dots[[nm]]
    row
  }

  make_fixture <- function(tag, rows) {
    dir <- file.path(work, tag)
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    con <- file(file.path(dir, "figure_manifest.tsv"), open = "w", encoding = "UTF-8")
    if (length(rows)) {
      df <- as.data.frame(do.call(rbind, lapply(rows, function(r) unlist(r[cols]))),
                          stringsAsFactors = FALSE)
      write.table(df, con, sep = "\t", quote = FALSE, row.names = FALSE, col.names = TRUE)
    } else {
      writeLines(paste(cols, collapse = "\t"), con)
    }
    close(con)
    for (r in rows) {
      files <- c(r$script, trimws(unlist(strsplit(r$source_data, "[,;]"))), r$output_file)
      for (f in files) {
        if (nzchar(f) && toupper(f) != "NA") {
          file.create(file.path(dir, f), showWarnings = FALSE)
        }
      }
    }
    dir
  }

  run_core <- function(dir) {
    checks <- run_scientific_audit(dir)
    list(overall = overall_status(checks),
         rules = data.frame(rule = vapply(checks, function(x) x$rule, character(1)),
                            status = vapply(checks, function(x) x$status, character(1)),
                            stringsAsFactors = FALSE))
  }

  run_sc <- function(dir, tag) {
    out <- file.path(work, paste0("sc_", tag, ".json"))
    err <- paste0(out, ".stderr")
    status <- suppressWarnings(system2(r_runner, c(shQuote(sc_script), shQuote(dir), "--json"),
                                       stdout = out, stderr = err))
    if (is.null(status)) status <- 0L
    txt <- paste(readLines(out, warn = FALSE), collapse = "")
    hits <- regmatches(txt, gregexpr('"rule":"([^"]+)","status":"([^"]+)"', txt, perl = TRUE))[[1]]
    rules <- if (length(hits)) {
      data.frame(rule = sub('^"rule":"([^"]+)",.*$', "\\1", hits, perl = TRUE),
                 status = sub('^.*"status":"([^"]+)"$', "\\1", hits, perl = TRUE),
                 stringsAsFactors = FALSE)
    } else {
      data.frame(rule = character(), status = character(), stringsAsFactors = FALSE)
    }
    overall <- sub('.*"overall_status":"([^"]+)".*', "\\1", txt, perl = TRUE)
    list(exit = as.integer(status), overall = overall, rules = rules)
  }

  has_status <- function(res, rule, status) {
    any(res$rules$rule == rule & res$rules$status == status)
  }

  all_sc <- list()
  both <- function(tag, rows) {
    dir <- make_fixture(tag, rows)
    res <- list(core = run_core(dir), sc = run_sc(dir, tag))
    all_sc[[tag]] <<- res$sc
    res
  }

  ## ---- 1. pairing/test semantics -------------------------------------------
  r <- both("t01_unpaired_selfconsistent", list(base_row()))
  check("t01 core: unpaired + 'unpaired t-test' -> pairing_test_consistency PASS",
        has_status(r$core, "pairing_test_consistency", "PASS") && r$core$overall == "PASS")
  check("t01 sc: unpaired + 'unpaired t-test' -> no pairing_test_contradiction FAIL (bug regression)",
        !has_status(r$sc, "pairing_test_contradiction", "FAIL"))
  check("t01 sc: overall PASS", identical(r$sc$overall, "PASS"))
  check("t01 both: n guard PASS for n=6",
        has_status(r$core, "n", "PASS") && has_status(r$sc, "n", "PASS"))

  r <- both("t02_unpaired_student", list(base_row(statistical_test = "Student's t-test")))
  check("t02 core: undetermined test name is not false-killed",
        has_status(r$core, "pairing_test_consistency", "PASS"))
  check("t02 sc: undetermined test name is not false-killed",
        !has_status(r$sc, "pairing_test_contradiction", "FAIL") && identical(r$sc$overall, "PASS"))

  r <- both("t03_paired_selfconsistent", list(base_row(pairing = "paired", statistical_test = "paired t-test")))
  check("t03 core: paired + 'paired t-test' PASS", has_status(r$core, "pairing_test_consistency", "PASS"))
  check("t03 sc: paired + 'paired t-test' PASS",
        !has_status(r$sc, "pairing_test_contradiction", "FAIL") && identical(r$sc$overall, "PASS"))

  r <- both("t04_paired_signedrank", list(base_row(pairing = "paired", statistical_test = "Wilcoxon signed-rank test")))
  check("t04 core: paired + signed-rank PASS", has_status(r$core, "pairing_test_consistency", "PASS"))
  check("t04 sc: paired + signed-rank PASS", !has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t05_unpaired_ranksum", list(base_row(statistical_test = "Wilcoxon rank-sum test")))
  check("t05 core: unpaired + rank-sum PASS", has_status(r$core, "pairing_test_consistency", "PASS"))
  check("t05 sc: unpaired + rank-sum PASS", !has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t06_paired_unpairedtest", list(base_row(pairing = "paired", statistical_test = "unpaired t-test")))
  check("t06 core: paired + unpaired test -> FAIL (true contradiction kept)",
        has_status(r$core, "pairing_test_consistency", "FAIL"))
  check("t06 sc: paired + unpaired test -> FAIL (true contradiction kept)",
        has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t07_paired_mannwhitney", list(base_row(pairing = "paired", statistical_test = "Mann-Whitney U test")))
  check("t07 core: paired + Mann-Whitney -> FAIL", has_status(r$core, "pairing_test_consistency", "FAIL"))
  check("t07 sc: paired + Mann-Whitney -> FAIL", has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t08_paired_welch", list(base_row(pairing = "paired", statistical_test = "Welch two-sample t-test")))
  check("t08 core: paired + Welch -> FAIL", has_status(r$core, "pairing_test_consistency", "FAIL"))
  check("t08 sc: paired + Welch -> FAIL", has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t09_unpaired_pairedtest", list(base_row(statistical_test = "paired t-test")))
  check("t09 core: unpaired + paired t-test -> FAIL", has_status(r$core, "pairing_test_consistency", "FAIL"))
  check("t09 sc: unpaired + paired t-test -> FAIL", has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t10_unpaired_signedrank", list(base_row(statistical_test = "Wilcoxon signed-rank test")))
  check("t10 core: unpaired + signed-rank -> FAIL", has_status(r$core, "pairing_test_consistency", "FAIL"))
  check("t10 sc: unpaired + signed-rank -> FAIL", has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  r <- both("t11_descriptive_legal", list(base_row(pairing = "not_applicable",
                                                   statistical_unit = "patient",
                                                   statistical_test = "descriptive")))
  check("t11 core: legal descriptive declaration PASS", r$core$overall == "PASS")
  check("t11 sc: legal descriptive declaration PASS", identical(r$sc$overall, "PASS"))

  r <- both("t12_descriptive_umap", list(base_row(pairing = "not_applicable",
                                                  statistical_unit = "patient",
                                                  statistical_test = "Descriptive (UMAP)")))
  check("t12 core: descriptive UMAP declaration PASS", r$core$overall == "PASS")
  check("t12 sc: descriptive UMAP declaration PASS", identical(r$sc$overall, "PASS"))

  r <- both("t13_case_insensitive", list(base_row(pairing = "PAIRED", statistical_test = "Paired T-Test")))
  check("t13 core: case-insensitive pairing/test PASS", has_status(r$core, "pairing_test_consistency", "PASS"))
  check("t13 sc: case-insensitive pairing/test PASS", !has_status(r$sc, "pairing_test_contradiction", "FAIL"))

  ## ---- 2. n must be a positive finite integer --------------------------------
  n_cases <- list(
    list(tag = "t14_n_fraction", n = "2.5", expect = "FAIL"),
    list(tag = "t15_n_inf", n = "Inf", expect = "FAIL"),
    list(tag = "t16_n_zero", n = "0", expect = "FAIL"),
    list(tag = "t17_n_negative", n = "-3", expect = "FAIL"),
    list(tag = "t18_n_text", n = "abc", expect = "FAIL"),
    list(tag = "t19_n_blank", n = "", expect = "FAIL"),
    list(tag = "t20_n_float_integer", n = "6.0", expect = "PASS"))
  for (case in n_cases) {
    r <- both(case$tag, list(base_row(n = case$n)))
    check(sprintf("%s core: n=%s -> n rule %s", case$tag, case$n, case$expect),
          has_status(r$core, "n", case$expect))
    check(sprintf("%s sc: n=%s -> n rule %s", case$tag, case$n, case$expect),
          has_status(r$sc, "n", case$expect))
  }

  ## ---- 3. pseudoreplication-prone statistical units (shared EN+ZH vocabulary) -
  unit_cases <- list(
    list(tag = "t21_unit_cell", unit = "cell", expect = "FAIL"),
    list(tag = "t22_unit_cells_case", unit = "Cells", expect = "FAIL"),
    list(tag = "t23_unit_roi", unit = "ROI", expect = "FAIL"),
    list(tag = "t24_unit_pixel", unit = "pixel", expect = "FAIL"),
    list(tag = "t25_unit_nuclei", unit = "nuclei", expect = "FAIL"),
    list(tag = "t26_unit_zh_field", unit = "视野", expect = "FAIL"),
    list(tag = "t27_unit_zh_cell", unit = "细胞", expect = "FAIL"),
    list(tag = "t28_unit_zh_pixel", unit = "像素", expect = "FAIL"),
    list(tag = "t29_unit_zh_nucleus", unit = "核", expect = "FAIL"),
    list(tag = "t30_unit_patient", unit = "patient", expect = "PASS"),
    list(tag = "t31_unit_sample", unit = "sample", expect = "PASS"),
    list(tag = "t32_unit_donor", unit = "donor", expect = "PASS"))
  for (case in unit_cases) {
    r <- both(case$tag, list(base_row(statistical_unit = case$unit)))
    check(sprintf("%s core: unit=%s -> statistical_unit %s", case$tag, case$unit, case$expect),
          has_status(r$core, "statistical_unit", case$expect))
    if (identical(case$expect, "FAIL")) {
      check(sprintf("%s sc: unit=%s -> single_cell_pseudoreplication FAIL", case$tag, case$unit),
            has_status(r$sc, "single_cell_pseudoreplication", "FAIL"))
    } else {
      ## B1 only emits a check for pseudoreplication-prone units; a legal unit
      ## must produce no FAIL and an overall PASS.
      check(sprintf("%s sc: unit=%s -> no pseudoreplication FAIL, overall PASS", case$tag, case$unit),
            !has_status(r$sc, "single_cell_pseudoreplication", "FAIL") && identical(r$sc$overall, "PASS"))
    }
  }

  r <- both("t33_unit_multirow_legal",
            list(base_row(panel = "a", statistical_unit = "mouse"),
                 base_row(panel = "b", statistical_unit = "patient", pairing = "paired",
                          statistical_test = "Wilcoxon signed-rank test")))
  check("t33 core: multi-row legal manifest PASS", r$core$overall == "PASS")
  check("t33 sc: multi-row legal manifest PASS", identical(r$sc$overall, "PASS"))

  ## ---- 4. missing/invalid pairing -------------------------------------------
  r <- both("t34_pairing_blank", list(base_row(pairing = "")))
  check("t34 core: blank pairing -> pairing FAIL", has_status(r$core, "pairing", "FAIL"))
  check("t34 sc: blank pairing -> pairing FAIL", has_status(r$sc, "pairing", "FAIL"))

  r <- both("t35_pairing_invalid", list(base_row(pairing = "maybe")))
  check("t35 core: invalid pairing -> pairing FAIL", has_status(r$core, "pairing", "FAIL"))
  check("t35 sc: invalid pairing -> pairing FAIL", has_status(r$sc, "pairing", "FAIL"))

  ## ---- 5. empty manifest ------------------------------------------------------
  r <- both("t36_empty_manifest", list())
  check("t36 core: empty manifest -> manifest_schema FAIL",
        has_status(r$core, "manifest_schema", "FAIL"))
  check("t36 sc: empty manifest -> manifest_schema FAIL",
        has_status(r$sc, "manifest_schema", "FAIL"))

  ## ---- 6. single_cell_audit preserved rules (B4/B6) after refactor ------------
  r <- both("t37_b4_warning", list(base_row(statistical_unit = "cell",
                                            statistical_test = "descriptive umap")))
  check("t37 sc: cell-level descriptive view still WARNING (B4)",
        has_status(r$sc, "cell_level_as_inference", "WARNING"))
  check("t37 sc: pseudo unit still FAIL (B1)",
        has_status(r$sc, "single_cell_pseudoreplication", "FAIL"))

  r <- both("t38_b6_de_sample_level", list(base_row(statistical_test = "pseudobulk differential expression")))
  check("t38 sc: sample-level DE still PASS (B6)",
        has_status(r$sc, "cell_level_de_pseudoreplication", "PASS") && identical(r$sc$overall, "PASS"))

  r <- both("t39_b6_de_cell_level", list(base_row(statistical_unit = "cell",
                                                  statistical_test = "differential expression")))
  check("t39 sc: cell-level DE still FAIL (B6)",
        has_status(r$sc, "cell_level_de_pseudoreplication", "FAIL"))

  ## ---- 7. missing manifest file (pre-existing behavior preserved) ------------
  dir <- file.path(work, "t40_no_manifest")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  core <- run_core(dir)
  sc <- run_sc(dir, "t40_no_manifest")
  all_sc[["t40_no_manifest"]] <- sc
  check("t40 core: missing manifest -> manifest_existence FAIL",
        has_status(core, "manifest_existence", "FAIL"))
  check("t40 sc: missing manifest -> manifest_existence FAIL",
        has_status(sc, "manifest_existence", "FAIL"))

  ## ---- 8. exit-code contract for every subprocess run -------------------------
  for (tag in names(all_sc)) {
    res <- all_sc[[tag]]
    expected <- if (identical(res$overall, "FAIL")) 1L else 0L
    check(sprintf("exit-code contract %s (overall=%s exit=%d)", tag, res$overall, res$exit),
          identical(res$exit, expected))
  }

  cat(sprintf("\n%d checks passed, %d failed\n", n_pass, n_fail))
  if (n_fail) {
    cat("Failed checks:\n")
    for (f in failures) cat(sprintf("  - %s\n", f))
    return(1L)
  }
  cat("INFERENCE GUARD TESTS PASS\n")
  0L
}

status <- main()
if (!identical(status, 0L)) quit(status = status)
