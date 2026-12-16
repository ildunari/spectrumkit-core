import Foundation

// The readable evidence page (evidence.html): one self-contained HTML file with
// inline styles and no scripts, fonts or images, so it opens offline and nothing
// is fetched. Every number is printed from the EvidenceReport, the same object
// evidence.json holds, so the page and the JSON cannot disagree.

public enum EvidenceHTMLWriter {
    public static func html(_ report: EvidenceReport) -> String {
        var body = ""
        body += "<h1>Evidence report: \(e(report.project.name))</h1>\n"
        body += "<p class=\"meta\">Generated \(e(report.generatedAt)) by \(e(report.software.tool.name)) \(e(report.software.tool.version))"
        body += report.software.build.map { " (build \(e($0)))" } ?? " (build not recorded)"
        body += ". Evidence format \(report.evidenceVersion). Disclosure: \(e(report.disclosure.mode)).</p>\n"
        body += "<div class=\"warn\"><strong>A hash is not validity.</strong> The SHA-256 values show that files are byte-for-byte the ones described. "
        body += "They do not show that a measurement or result is valid, and they are not a trusted timestamp. Nothing here was recomputed or reviewed.</div>\n"
        if !report.disclosure.omitted.isEmpty {
            body += "<h2>Left out of this shared report</h2>\n<ul>" + report.disclosure.omitted.map { "<li>\(e($0))</li>" }.joined() + "</ul>\n"
        }
        body += completeness(report)
        body += software(report)
        body += inputs(report)
        body += processing(report)
        body += fits(report)
        body += references(report)
        body += quantification(report)
        body += replicatesAndExclusions(report)
        body += runLog(report)
        body += "<h2>Limitations</h2>\n<ul>" + report.limitations.map { "<li>\(e($0))</li>" }.joined() + "</ul>\n"
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Evidence report</title>
        <style>
        :root { color-scheme: light dark; --fg: #1d1d1f; --bg: #ffffff; --muted: #5f5f66; --line: #d2d2d7; --warn: #fff4d6; --warnline: #c79a00; }
        @media (prefers-color-scheme: dark) { :root { --fg: #f2f2f7; --bg: #1c1c1e; --muted: #a1a1a6; --line: #3a3a3c; --warn: #3a3020; --warnline: #c79a00; } }
        body { font: 14px/1.45 -apple-system, system-ui, sans-serif; color: var(--fg); background: var(--bg); margin: 0 auto; padding: 16px; max-width: 1100px; }
        h1 { font-size: 22px; } h2 { font-size: 17px; margin-top: 28px; border-bottom: 1px solid var(--line); padding-bottom: 4px; } h3 { font-size: 15px; }
        .meta, .note { color: var(--muted); }
        .warn { background: var(--warn); border-left: 4px solid var(--warnline); padding: 8px 12px; margin: 12px 0; }
        .scroll { overflow-x: auto; }
        table { border-collapse: collapse; margin: 8px 0; font-size: 13px; }
        th, td { border: 1px solid var(--line); padding: 3px 7px; text-align: left; vertical-align: top; }
        code { font: 12px ui-monospace, Menlo, monospace; word-break: break-all; }
        .state { font-weight: 600; white-space: nowrap; }
        </style>
        </head>
        <body>
        \(body)</body>
        </html>

        """
    }

    // MARK: Sections

    static func completeness(_ report: EvidenceReport) -> String {
        let rows = report.completeness.map { section in
            let counts = section.counts.keys.sorted().map { "\($0): \(section.counts[$0] ?? 0)" }.joined(separator: ", ")
            return [e(section.section), state(section.state), e(counts), e(section.notes.joined(separator: " "))]
        }
        return "<h2>Completeness</h2>\n<p class=\"note\">Computed means SpectrumKit computed and recorded it, not that it is correct. "
            + "Reviewed is never shown: no review is recorded.</p>\n" + table(["Section", "State", "Items", "Notes"], rows)
    }

    static func software(_ report: EvidenceReport) -> String {
        let rows = report.software.algorithms.map { [e($0.component), e($0.version), e($0.origin)] }
        return "<h2>Software and algorithm versions</h2>\n" + table(["Component", "Version", "Origin"], rows)
    }

    static func inputs(_ report: EvidenceReport) -> String {
        let rows = report.inputs.map { input in
            [e(input.fileName), "\(input.byteCount)", "<code>\(e(input.sha256))</code>", e(input.decoder ?? input.format ?? ""),
             e(input.path ?? ""), e(input.id.flatMap { report.bundledInputs[$0] } ?? "not included")]
        }
        return "<h2>Inputs</h2>\n" + table(["File", "Bytes", "SHA-256", "Read as", "Path", "In bundle"], rows)
    }

    static func processing(_ report: EvidenceReport) -> String {
        var html = "<h2>Processing history</h2>\n"
        for record in report.spectra {
            html += "<h3>\(e(record.name))</h3>\n"
            if let origin = record.combinedFrom {
                html += "<p>Made by \(e(origin.operation.rawValue)) of: " + origin.members.map { e($0.name ?? $0.entryID.uuidString) }.joined(separator: ", ") + "</p>\n"
            } else {
                html += "<p class=\"note\">From \(e(record.sourceFile ?? "no file")) (input \(e(record.inputID ?? "none")))</p>\n"
            }
            if record.history.isEmpty {
                html += "<p class=\"note\">No processing steps.</p>\n"
            } else {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let rows = record.history.enumerated().map { index, step in
                    // The settings as evidence.json stores them, so two workflows never look alike.
                    let settings = Self.settings(of: step, encoder: encoder)
                    return ["\(index + 1)", e(step.kind.rawValue), "\(step.parameters.version)", step.isEnabled ? "on" : "off",
                            "<code>\(e(settings))</code>"]
                }
                html += table(["#", "Step", "Parameter format", "Applied", "Settings"], rows)
            }
        }
        return html
    }

    static func fits(_ report: EvidenceReport) -> String {
        var html = "<h2>Fits</h2>\n"
        if report.fits.isEmpty { return html + "<p class=\"note\">No saved fits.</p>\n" }
        for fit in report.fits {
            let unit = fit.xUnit?.symbol ?? ""
            html += "<h3>\(e(fit.spectrum ?? fit.entryID.uuidString)): \(n(fit.range.lowerBound))–\(n(fit.range.upperBound)) \(e(unit))</h3>\n"
            html += "<p>State: \(state(fit.state)). R² \(fit.rSquared.map(n) ?? "n/a"), residual RMS \(fit.residualRMS.map(n) ?? "n/a") over \(fit.residualPoints) points"
            html += fit.upToDate ? ".</p>\n" : "; <strong>stale</strong>.</p>\n"
            if let d = fit.diagnostics {
                html += "<p>Solver \(e(d.solver)) v\(d.solverVersion), stopped: \(e(d.termination)) after \(d.iterations) iterations; "
                html += "\(d.pointCount) points, \(d.freeParameterCount) free parameters\(d.residualVariance.map { ", s² " + n($0) } ?? "").</p>\n"
            } else {
                html += "<p><strong>\(e(fit.diagnosticsNote ?? FitResult.diagnosticsUnavailableMessage))</strong></p>\n"
            }
            if let baseline = fit.baseline {
                let kind: String = baseline.kind.rawValue
                html += "<p>Baseline \(e(kind)): offset \(n(baseline.offset)), slope \(n(baseline.slope)) per \(e(unit.isEmpty ? "x unit" : unit)), about x = \(n(baseline.referenceX)).</p>\n"
            }
            if !fit.notes.isEmpty { html += "<ul>" + fit.notes.map { "<li>\(e($0))</li>" }.joined() + "</ul>\n" }
            var rows: [[String]] = []
            for (index, component) in fit.components.enumerated() {
                for parameter in component.model.parameters {
                    let row = fit.diagnostics?.parameters.first { $0.componentID == component.id && $0.parameter == parameter }
                    let error = row?.standardError.map(n) ?? row?.suppressed.map { "suppressed: \($0)" } ?? "unavailable"
                    rows.append(["\(index + 1)", e(component.model.rawValue), e(parameter.rawValue), component.values[parameter].map(n) ?? "",
                                 e(error), row?.atBound == true ? "yes" : (row == nil ? "unknown" : "no"),
                                 component.locked.contains(parameter) ? "locked" : (component.ties[parameter] != nil ? "tied" : "")])
                }
            }
            html += table(["Peak", "Model", "Parameter", "Value", "Standard error", "At bound", "Held"], rows)
        }
        return html + "<p class=\"note\">Standard errors are linearized estimates assuming independent, equal noise; they are not confidence intervals.</p>\n"
    }

    /// A step's parameters as the step's JSON stores them, keys sorted.
    static func settings(of step: ProcessingStep, encoder: JSONEncoder) -> String {
        guard let data = try? encoder.encode(step),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parameters = object["parameters"],
              let encoded = try? JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: encoded, encoding: .utf8) else { return "unavailable" }
        return text
    }

    static func references(_ report: EvidenceReport) -> String {
        var html = "<h2>References and library searches</h2>\n"
        let rows = report.references.map { r in
            [e(r.name ?? r.referenceID.uuidString), "<code>\(e(r.recordedHash))</code>", e(r.source ?? "unknown"), e(r.license ?? "unknown"),
             r.libraryHashMatches.map { $0 ? "yes" : "no" } ?? "not checked", state(r.state), e(r.notes.joined(separator: " "))]
        }
        html += rows.isEmpty ? "<p class=\"note\">No references recorded as used.</p>\n"
            : table(["Reference", "Recorded hash", "Source", "License", "Library copy matches", "State", "Notes"], rows)
        for search in report.identifications {
            html += "<h3>Search on \(e(search.spectrum ?? search.entryID.uuidString))</h3>\n"
            html += "<p class=\"note\">Methods: " + search.methods.map { "\(e($0.name)) (weight \(n($0.weight)))" }.joined(separator: ", ")
                + ". Scores are similarities, not probabilities.</p>\n"
            html += table(["Rank", "Reference", "Score", "Content hash"], search.hits.enumerated().map { index, hit in
                ["\(index + 1)", e(hit.name), n(hit.score), "<code>\(e(hit.contentHash))</code>"]
            })
        }
        return html
    }

    static func quantification(_ report: EvidenceReport) -> String {
        guard !report.quantification.isEmpty else { return "" }
        let rows = report.quantification.map { q -> [String] in
            let range: String = q.calibratedRange.map { "\(n($0.lowerBound))–\(n($0.upperBound)) \(e(q.concentrationUnit))" } ?? "unknown"
            let limits: [String] = [q.limitOfDetection, q.limitOfQuantitation].map { $0.map(n) ?? "" }
            let pls: [String] = [q.components.map(String.init) ?? "", q.hotellingLimit.map(n) ?? "", q.residualLimit.map(n) ?? ""]
            let head: [String] = [e(q.name), "\(q.version)", e(q.model), e(q.analyte), range, "\(q.standards)"]
            return head + limits + pls + [state(q.state), e(q.notes.joined(separator: " "))]
        }
        return "<h2>Quantification methods</h2>\n"
            + table(["Method", "Version", "Model", "Analyte", "Calibrated range", "Standards", "LOD", "LOQ", "PLS components",
                     "T² limit", "Q limit", "State", "Notes"], rows)
    }

    static func replicatesAndExclusions(_ report: EvidenceReport) -> String {
        var html = ""
        if !report.replicateGroups.isEmpty {
            html += "<h2>Combined entries (replicates)</h2>\n" + table(["Entry", "Operation", "Members", "State", "Notes"], report.replicateGroups.map { g in
                [e(g.name), e(g.operation), e(g.memberNames.map { $0 ?? "missing" }.joined(separator: ", ")), state(g.state), e(g.notes.joined(separator: " "))]
            })
        }
        html += "<h2>Excluded, turned off or failed</h2>\n"
        html += report.exclusions.isEmpty ? "<p class=\"note\">Nothing listed.</p>\n"
            : table(["Kind", "Spectrum", "Detail"], report.exclusions.map { [e($0.kind), e($0.subject), e($0.detail)] })
        return html
    }

    static func runLog(_ report: EvidenceReport) -> String {
        guard let log = report.runLog else { return "" }
        var html = "<h2>Recipe run</h2>\n<p>Recipe \(e(log.recipe.name)) version \(log.recipe.version), \(log.planned) spectra planned; "
        html += "\(log.counts.ok) ok, \(log.counts.flagged) flagged, \(log.counts.failed) failed\(log.stopped ? ", stopped early" : "").</p>\n"
        return html + table(["Spectrum", "Status", "State", "Flags"], log.items.map { item in
            [e(item.name), e(item.status), state(item.state), e(item.flags.joined(separator: "; "))]
        })
    }

    // MARK: Helpers

    static func table(_ headers: [String], _ rows: [[String]]) -> String {
        var html = "<div class=\"scroll\"><table>\n<tr>" + headers.map { "<th>\(e($0))</th>" }.joined() + "</tr>\n"
        for row in rows { html += "<tr>" + row.map { "<td>\($0)</td>" }.joined() + "</tr>\n" }
        return html + "</table></div>\n"
    }

    static func state(_ state: EvidenceState) -> String {
        "<span class=\"state\">\(e(state.title))</span>"
    }

    /// Six significant figures, as the JSON's numbers rounded for reading.
    static func n(_ value: Double) -> String {
        guard value.isFinite else { return value.isNaN ? "nan" : (value > 0 ? "inf" : "-inf") }
        return String(format: "%.6g", value)
    }

    /// Escapes text for HTML.
    static func e(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }
}
