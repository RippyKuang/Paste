/// Convert Markdown with inline `$...$` and display `$$...$$` LaTeX math into native Typst markup
/// using `mitex` for pure-Rust offline LaTeX-to-Typst math conversion.
pub fn markdown_to_typst(md: &str) -> String {
    let mut out = String::with_capacity(md.len() + 128);
    let lines: Vec<&str> = md.lines().collect();
    let mut i = 0usize;
    let mut in_code_fence = false;
    let mut in_display_math = false;
    let mut math_buf = String::new();
    let mut last_prose_line = None;

    while i < lines.len() {
        let line = lines[i];
        let trimmed = line.trim();

        // Fenced code blocks
        if trimmed.starts_with("```") {
            if !in_code_fence {
                in_code_fence = true;
                let code_lang = trimmed.trim_start_matches('`').trim();
                out.push_str("```");
                out.push_str(code_lang);
                out.push('\n');
            } else {
                in_code_fence = false;
                out.push_str("```\n");
            }
            i += 1;
            continue;
        }
        if in_code_fence {
            out.push_str(line);
            out.push('\n');
            i += 1;
            continue;
        }

        // Multi-line $$ ... $$ display math blocks
        if in_display_math {
            if let Some(pos) = trimmed.find("$$") {
                math_buf.push_str(&trimmed[..pos]);
                emit_display_math(&mut out, &math_buf);
                math_buf.clear();
                in_display_math = false;
            } else {
                math_buf.push_str(line);
                math_buf.push('\n');
            }
            i += 1;
            continue;
        }

        if trimmed.starts_with("$$") {
            let after = &trimmed[2..];
            if let Some(end_pos) = after.find("$$") {
                // Single-line $$ ... $$
                emit_display_math(&mut out, &after[..end_pos]);
            } else {
                in_display_math = true;
                math_buf.clear();
                math_buf.push_str(after);
                math_buf.push('\n');
            }
            i += 1;
            continue;
        }

        let body = line.trim_start_matches([' ', '\t']);
        let indent = &line[..line.len() - body.len()];

        // Headings (#, ##, ###)
        if let Some(rest) = trimmed.strip_prefix("#### ") {
            out.push_str("==== ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if let Some(rest) = trimmed.strip_prefix("### ") {
            out.push_str("=== ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if let Some(rest) = trimmed.strip_prefix("## ") {
            out.push_str("== ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if let Some(rest) = trimmed.strip_prefix("# ") {
            out.push_str("= ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if let Some(rest) = trimmed.strip_prefix("> ") {
            out.push_str("#block(inset: (left: 8pt, y: 2pt), stroke: (left: 2pt + rgb(\"#94A3B8\")))[");
            out.push_str(&convert_inline_markdown(rest));
            out.push_str("]\n");
        } else if let Some(rest) = trimmed.strip_prefix("- [x] ").or_else(|| trimmed.strip_prefix("- [X] ")) {
            out.push_str(indent);
            out.push_str("- [✓] ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if let Some(rest) = trimmed.strip_prefix("- [ ] ") {
            out.push_str(indent);
            out.push_str("- [☐] ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if let Some(rest) = trimmed.strip_prefix("- ").or_else(|| trimmed.strip_prefix("* ")) {
            out.push_str(indent);
            out.push_str("- ");
            out.push_str(&convert_inline_markdown(rest));
            out.push('\n');
        } else if trimmed == "---" || trimmed == "***" {
            out.push_str("#line(length: 100%, stroke: 0.5pt + rgb(\"#CBD5E1\"))\n");
        } else if trimmed.is_empty() {
            out.push('\n');
        } else {
            // Typst collapses ordinary spaces in prose. Keep each full Tab
            // visible and start indented lines below the preceding text.
            let levels = indent.replace('\t', "    ").len() / 4;
            if levels > 0 {
                if i > 0 && last_prose_line == Some(i - 1) {
                    out.push_str("\\\n");
                }
                out.push_str(indent);
                out.push_str(&format!("#h({levels}em)"));
                out.push_str(&convert_inline_markdown(body));
            } else {
                out.push_str(&convert_inline_markdown(line));
            }
            out.push('\n');
            last_prose_line = Some(i);
        }

        i += 1;
    }

    if in_display_math && !math_buf.is_empty() {
        emit_display_math(&mut out, &math_buf);
    }

    out
}

fn emit_display_math(out: &mut String, latex: &str) {
    let trimmed = latex.trim();
    if trimmed.is_empty() {
        return;
    }
    match mitex::convert_math(trimmed, None) {
        Ok(typst_math) => {
            out.push_str("$ ");
            out.push_str(typst_math.trim());
            out.push_str(" $\n");
        }
        Err(_) => {
            // Fallback raw block if incomplete LaTeX while typing
            out.push_str("```latex\n");
            out.push_str(trimmed);
            out.push_str("\n```\n");
        }
    }
}

fn convert_inline_markdown(line: &str) -> String {
    let mut out = String::with_capacity(line.len() + 32);
    let chars: Vec<char> = line.chars().collect();
    let n = chars.len();
    let mut i = 0;

    while i < n {
        // Inline code `...`
        if chars[i] == '`' {
            let start = i + 1;
            let mut j = start;
            while j < n && chars[j] != '`' {
                j += 1;
            }
            if j < n {
                out.push('`');
                for ch in &chars[start..j] {
                    out.push(*ch);
                }
                out.push('`');
                i = j + 1;
                continue;
            }
        }

        // Inline display $$...$$ or inline $...$
        if chars[i] == '$' && (i == 0 || chars[i - 1] != '\\') {
            let is_double = i + 1 < n && chars[i + 1] == '$';
            let delim_len = if is_double { 2 } else { 1 };
            let start = i + delim_len;
            let mut j = start;
            let mut found = None;
            while j < n {
                if chars[j] == '$' && chars[j - 1] != '\\' {
                    if is_double {
                        if j + 1 < n && chars[j + 1] == '$' {
                            found = Some(j);
                            break;
                        }
                    } else {
                        found = Some(j);
                        break;
                    }
                }
                j += 1;
            }
            if let Some(end) = found {
                let latex: String = chars[start..end].iter().collect();
                match mitex::convert_math(latex.trim(), None) {
                    Ok(typst_math) => {
                        if is_double {
                            out.push_str("$ ");
                            out.push_str(typst_math.trim());
                            out.push_str(" $");
                        } else {
                            out.push('$');
                            out.push_str(typst_math.trim());
                            out.push('$');
                        }
                    }
                    Err(_) => {
                        out.push('`');
                        out.push_str(latex.trim());
                        out.push('`');
                    }
                }
                i = end + delim_len;
                continue;
            }
        }

        // Bold **...** -> *...* in Typst
        if i + 1 < n && chars[i] == '*' && chars[i + 1] == '*' {
            let start = i + 2;
            let mut j = start;
            while j + 1 < n && !(chars[j] == '*' && chars[j + 1] == '*') {
                j += 1;
            }
            if j + 1 < n {
                let inner: String = chars[start..j].iter().collect();
                out.push('*');
                out.push_str(&convert_inline_markdown(&inner));
                out.push('*');
                i = j + 2;
                continue;
            }
        }

        // Italic *...* -> _..._ in Typst
        if chars[i] == '*' && (i + 1 < n && chars[i + 1] != ' ') {
            let start = i + 1;
            let mut j = start;
            while j < n && chars[j] != '*' {
                j += 1;
            }
            if j < n {
                let inner: String = chars[start..j].iter().collect();
                out.push('_');
                out.push_str(&convert_inline_markdown(&inner));
                out.push('_');
                i = j + 1;
                continue;
            }
        }

        // Wiki link [[target]] styled as pill
        if i + 1 < n && chars[i] == '[' && chars[i + 1] == '[' {
            let start = i + 2;
            let mut j = start;
            while j + 1 < n && !(chars[j] == ']' && chars[j + 1] == ']') {
                j += 1;
            }
            if j + 1 < n {
                let target: String = chars[start..j].iter().collect();
                out.push_str("#text(fill: rgb(\"#4F46E5\"), weight: \"semibold\")[↗ ");
                out.push_str(&escape_typst_text(&target));
                out.push(']');
                i = j + 2;
                continue;
            }
        }

        // Escape bare Typst special characters in plain prose
        match chars[i] {
            '#' | '@' | '<' | '>' | '\\' => {
                out.push('\\');
                out.push(chars[i]);
            }
            c => out.push(c),
        }
        i += 1;
    }

    out
}

fn escape_typst_text(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        if matches!(c, '#' | '@' | '$' | '*' | '_' | '[' | ']' | '<' | '>' | '\\') {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::markdown_to_typst;

    #[test]
    fn markdown_tabs_indent_prose_and_leave_fenced_code_intact() {
        assert_eq!(
            markdown_to_typst("    One\n        Two\n```\n    code\n```"),
            "    #h(1em)One\n\\\n        #h(2em)Two\n```\n    code\n```\n"
        );
    }

    #[test]
    fn markdown_list_indentation_survives_conversion() {
        assert_eq!(
            markdown_to_typst("- Parent\n    * Nested\n    - [x] Done\n    - [ ] Later\n- Next"),
            "- Parent\n    - Nested\n    - [✓] Done\n    - [☐] Later\n- Next\n"
        );
    }
}
