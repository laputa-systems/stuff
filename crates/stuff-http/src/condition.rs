#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Precondition {
    NotModified,
    Failed,
    None,
}

pub fn evaluate_preconditions(
    etag: Option<&str>,
    if_none_match: Option<&str>,
    if_match: Option<&str>,
) -> Precondition {
    if let Some(rule) = if_match {
        let matched = rule.split(',').any(|tag| strong_match(tag, etag));
        if !matched {
            return Precondition::Failed;
        }
    }
    if let Some(rule) = if_none_match {
        let matched = rule.split(',').any(|tag| weak_match(tag, etag));
        if matched {
            return Precondition::NotModified;
        }
    }
    Precondition::None
}

fn split_etag(tag: &str) -> (bool, &str) {
    let tag = tag.trim();
    match tag.strip_prefix("W/") {
        Some(rest) => (true, rest.trim()),
        None => (false, tag),
    }
}

fn strong_match(rule: &str, current: Option<&str>) -> bool {
    if rule.trim() == "*" {
        return current.is_some();
    }
    match current {
        Some(c) => {
            let (rule_weak, rule_opaque) = split_etag(rule);
            let (current_weak, current_opaque) = split_etag(c);
            !rule_weak && !current_weak && !rule_opaque.is_empty() && rule_opaque == current_opaque
        }
        None => false,
    }
}

fn weak_match(rule: &str, current: Option<&str>) -> bool {
    if rule.trim() == "*" {
        return current.is_some();
    }
    match current {
        Some(c) => {
            let (_, rule_opaque) = split_etag(rule);
            let (_, current_opaque) = split_etag(c);
            !rule_opaque.is_empty() && rule_opaque == current_opaque
        }
        None => false,
    }
}

/// The `Range` header to honor. A client that resumes a download names the file it has in `If-Range`; for any
/// other file, or for a date, which nothing here sends, it gets the whole one.
pub fn applicable_range<'a>(
    range: Option<&'a str>,
    if_range: Option<&str>,
    etag: Option<&str>,
) -> Option<&'a str> {
    range.filter(|_| if_range.is_none_or(|rule| rule.trim() != "*" && strong_match(rule, etag)))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RangeRequest {
    pub start: u64,
    pub end_inclusive: u64,
}

impl RangeRequest {
    pub fn len(&self) -> u64 {
        self.end_inclusive.saturating_sub(self.start).saturating_add(1)
    }

    pub fn is_empty(&self) -> bool {
        self.end_inclusive < self.start
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RangeError {
    Invalid,
    Unsatisfiable,
}

fn parse_position(text: &str) -> Result<u64, RangeError> {
    if text.is_empty() || !text.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err(RangeError::Invalid);
    }
    text.parse().map_err(|_| RangeError::Invalid)
}

pub fn parse_range(header: &str, size: u64) -> Result<Vec<RangeRequest>, RangeError> {
    let spec = header.strip_prefix("bytes=").ok_or(RangeError::Invalid)?;
    if size == 0 {
        return Err(RangeError::Unsatisfiable);
    }
    let mut out = Vec::new();
    for part in spec.split(',') {
        let part = part.trim();
        let (first, last) = part.split_once('-').ok_or(RangeError::Invalid)?;
        let range = if first.is_empty() {
            let suffix = parse_position(last)?;
            if suffix == 0 {
                return Err(RangeError::Invalid);
            }
            let start = size.saturating_sub(suffix);
            RangeRequest {
                start,
                end_inclusive: size - 1,
            }
        } else {
            let start = parse_position(first)?;
            if start >= size {
                return Err(RangeError::Unsatisfiable);
            }
            let end = if last.is_empty() {
                size - 1
            } else {
                let end = parse_position(last)?;
                end.min(size - 1)
            };
            if end < start {
                return Err(RangeError::Invalid);
            }
            RangeRequest {
                start,
                end_inclusive: end,
            }
        };
        out.push(range);
    }
    if out.is_empty() {
        return Err(RangeError::Invalid);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn conditionals() {
        let etag = Some("\"abc123\"");
        assert_eq!(
            evaluate_preconditions(etag, Some("\"abc123\""), None),
            Precondition::NotModified
        );
        assert_eq!(
            evaluate_preconditions(etag, Some("\"other\""), None),
            Precondition::None
        );
        assert_eq!(
            evaluate_preconditions(etag, Some("*"), None),
            Precondition::NotModified
        );
        assert_eq!(
            evaluate_preconditions(etag, None, Some("\"abc123\"")),
            Precondition::None
        );
        assert_eq!(
            evaluate_preconditions(etag, None, Some("\"other\"")),
            Precondition::Failed
        );
        assert_eq!(
            evaluate_preconditions(None, None, Some("*")),
            Precondition::Failed
        );
        assert_eq!(evaluate_preconditions(None, None, None), Precondition::None);
    }

    #[test]
    fn a_range_applies_only_to_the_file_that_if_range_names() {
        let etag = Some("\"abc123\"");
        let range = Some("bytes=5-");
        assert_eq!(applicable_range(range, None, etag), range);
        assert_eq!(applicable_range(range, Some("\"abc123\""), etag), range);
        for other in ["\"other\"", "W/\"abc123\"", "Sat, 26 Dec 2026 00:00:00 GMT", "*", ""] {
            assert_eq!(applicable_range(range, Some(other), etag), None, "{other}");
        }
        assert_eq!(applicable_range(range, Some("\"abc123\""), None), None);
        assert_eq!(applicable_range(None, None, etag), None);
    }

    #[test]
    fn weak_etag_comparison() {
        let etag = Some("\"abc123\"");
        assert_eq!(
            evaluate_preconditions(etag, Some("W/\"abc123\""), None),
            Precondition::NotModified
        );
        assert_eq!(
            evaluate_preconditions(etag, Some("\"abc123\", \"other\""), None),
            Precondition::NotModified
        );
        assert_eq!(
            evaluate_preconditions(Some("W/\"abc123\""), Some("\"abc123\""), None),
            Precondition::NotModified
        );
        assert_eq!(
            evaluate_preconditions(etag, None, Some("W/\"abc123\"")),
            Precondition::Failed
        );
        assert_eq!(
            evaluate_preconditions(etag, None, Some("abc123")),
            Precondition::Failed
        );
        assert_eq!(
            evaluate_preconditions(etag, None, Some("*")),
            Precondition::None
        );
        assert_eq!(
            evaluate_preconditions(etag, Some("*"), Some("\"nope\"")),
            Precondition::Failed
        );
    }

    #[test]
    fn ranges() {
        assert_eq!(
            parse_range("bytes=0-99", 1000).unwrap(),
            [RangeRequest { start: 0, end_inclusive: 99 }]
        );
        assert_eq!(
            parse_range("bytes=900-", 1000).unwrap(),
            [RangeRequest { start: 900, end_inclusive: 999 }]
        );
        assert_eq!(
            parse_range("bytes=-100", 1000).unwrap(),
            [RangeRequest { start: 900, end_inclusive: 999 }]
        );
        assert_eq!(
            parse_range("bytes=0-0,-1", 1000).unwrap(),
            [
                RangeRequest { start: 0, end_inclusive: 0 },
                RangeRequest { start: 999, end_inclusive: 999 }
            ]
        );
        assert_eq!(parse_range("bytes=0-99", 50).unwrap()[0].end_inclusive, 49);
        assert_eq!(parse_range("bytes=1000-", 1000).unwrap_err(), RangeError::Unsatisfiable);
        assert_eq!(parse_range("items=0-1", 1000).unwrap_err(), RangeError::Invalid);
        assert_eq!(parse_range("bytes=5-2", 1000).unwrap_err(), RangeError::Invalid);
        for header in ["bytes=+0-+1", "bytes=+0-1", "bytes=0-+1", "bytes=-+2"] {
            assert_eq!(parse_range(header, 1000).unwrap_err(), RangeError::Invalid, "{header}");
        }
        assert_eq!(parse_range("bytes=0-99", 0).unwrap_err(), RangeError::Unsatisfiable);
    }
}
