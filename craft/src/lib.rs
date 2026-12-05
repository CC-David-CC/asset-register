use base64::{Engine, engine::general_purpose::STANDARD};
use chrono::{DateTime, NaiveDate};
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use wasm_bindgen::prelude::*;

fn text<'a>(item: &'a Value, key: &str) -> Result<&'a str, String> {
    item[key]
        .as_str()
        .ok_or_else(|| "Invalid Asset Register project.".into())
}

fn site(value: &Value) -> Result<Value, String> {
    if value.is_null() {
        return Ok(Value::Null);
    }
    let id = text(value, "id")?;
    let name = text(value, "name")?;
    let zone = text(value, "zone")?;
    if id.is_empty()
        || id.len() > 64
        || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        || name.trim().is_empty()
        || name.chars().count() > 100
        || zone.is_empty()
        || zone.len() > 80
    {
        return Err("Invalid equipment site.".into());
    }
    Ok(json!({"id": id, "name": name, "zone": zone}))
}

fn current_site(history: &[Value]) -> &Value {
    history
        .iter()
        .rev()
        .find(|event| matches!(event["kind"].as_str(), Some("transfer" | "register")))
        .map(|event| &event["site"])
        .unwrap_or(&Value::Null)
}

fn operational_event(history: &[Value]) -> Option<&Value> {
    history.iter().rev().find(|event| event["kind"] != "transfer")
}

fn available(kind: &str) -> bool {
    matches!(kind, "register" | "return" | "repaired" | "recover")
}

fn next_event(
    previous: Option<&Value>,
    from: &Value,
    kind: &str,
    fields: &Value,
    at: &str,
) -> Result<Value, String> {
    let prior_kind = previous
        .and_then(|event| event["kind"].as_str())
        .unwrap_or("");
    let is_available = available(prior_kind);
    let assigned = prior_kind == "assign";
    let repairing = prior_kind == "repair";
    let missing = matches!(prior_kind, "loss" | "follow-up");
    let permitted = match kind {
        "register" => previous.is_none(),
        "assign" | "repair" | "transfer" => is_available,
        "return" => assigned,
        "repaired" => repairing,
        "retire" => is_available || repairing,
        "loss" => is_available || assigned || repairing,
        "follow-up" | "recover" | "replace" => missing,
        _ => false,
    };
    if !permitted {
        return Err("This action is unavailable in the current equipment state.".into());
    }
    let condition = text(fields, "condition")?;
    if !["Good", "Fair", "Damaged"].contains(&condition) {
        return Err("Choose an equipment condition.".into());
    }
    if matches!(kind, "follow-up" | "replace") && previous.is_some_and(|e| e["condition"] != condition) {
        return Err("Keep the missing item's last known condition.".into());
    }
    let due = fields["due"].as_str().unwrap_or("");
    if !due.is_empty() && (due.len() != 10 || NaiveDate::parse_from_str(due, "%Y-%m-%d").is_err()) {
        return Err("Enter a valid return date.".into());
    }
    let person = match kind {
        "assign" => fields["person"].as_str().unwrap_or("").trim(),
        "return" | "loss" if assigned => text(previous.unwrap_or(&Value::Null), "person")?,
        _ => "",
    };
    if kind == "assign" && person.is_empty() {
        return Err("Enter the holder’s name.".into());
    }
    let note = text(fields, "note")?.trim();
    if matches!(
        kind,
        "repair" | "repaired" | "retire" | "loss" | "follow-up" | "recover" | "replace" | "transfer"
    ) && note.is_empty()
    {
        return Err("Enter a reason for this event.".into());
    }
    let recorded_site = match kind {
        "register" | "transfer" => site(&fields["site"])?,
        _ => site(from)?,
    };
    let mut event = json!({
        "kind":kind,"at":at,"condition":condition,"person":person,
        "due":if kind=="assign"{due}else{""},"note":note
    });
    if kind == "transfer" {
        if recorded_site.is_null() || recorded_site["id"] == from["id"] {
            return Err("Choose a different destination site.".into());
        }
        event["from_site"] = site(from)?;
        event["location"] = json!(text(fields, "location")?.trim());
    }
    if !recorded_site.is_null() {
        event["site"] = recorded_site;
    }
    if kind == "follow-up" || kind == "loss" && fields.get("followUp").is_some() {
        let follow_up = fields["followUp"].as_str().unwrap_or("").trim();
        if follow_up.is_empty() || follow_up.chars().count() > 120 {
            return Err("Enter the name of the person responsible for follow-up.".into());
        }
        event["followUp"] = json!(follow_up);
    }
    if kind == "replace" {
        let replacement = fields["replacementId"].as_str().filter(|id| !id.is_empty())
            .ok_or("Choose the registered replacement equipment.")?;
        event["replacementId"] = json!(replacement);
    }
    Ok(event)
}

fn validate(assets: &[Value]) -> Result<(), String> {
    let invalid = "Invalid Asset Register project.";
    let mut ids = HashSet::new();
    let mut serials = HashSet::new();
    for a in assets {
        let id = text(a, "id")?;
        let serial = text(a, "serial")?.trim().to_lowercase();
        if id.trim().is_empty()
            || !ids.insert(id)
            || text(a, "name")?.trim().is_empty()
            || (!serial.is_empty() && !serials.insert(serial))
        {
            return Err(invalid.into());
        }
        text(a, "location")?;
        let history = a["history"]
            .as_array()
            .filter(|x| !x.is_empty())
            .ok_or(invalid)?;
        let mut previous = None;
        let mut current = &Value::Null;
        for e in history {
            let at = text(e, "at")?;
            DateTime::parse_from_rfc3339(at).map_err(|_| invalid)?;
            let kind = text(e, "kind")?;
            let expected = next_event(previous, current, kind, e, at)?;
            if ["person", "due", "site", "from_site", "location"]
                .iter()
                .any(|key| expected[*key] != e[*key])
                || ["followUp", "replacementId"].iter().any(|key| expected.get(key) != e.get(key))
            {
                return Err(invalid.into());
            }
            if matches!(kind, "register" | "transfer") {
                current = &e["site"];
            }
            if kind != "transfer" {
                previous = Some(e);
            }
        }
        let mut files = HashSet::new();
        for f in a["attachments"].as_array().ok_or(invalid)? {
            let id = text(f, "id")?;
            let bytes = STANDARD.decode(text(f, "data")?).map_err(|_| invalid)?;
            if id.trim().is_empty()
                || !files.insert(id)
                || text(f, "name")?.trim().is_empty()
                || f["size"].as_u64() != Some(bytes.len() as u64)
            {
                return Err(invalid.into());
            }
            text(f, "type")?;
        }
    }
    Ok(())
}

fn validate_replacements(assets: &[Value]) -> Result<(), String> {
    let ids: HashSet<_> = assets.iter().filter_map(|a| a["id"].as_str()).collect();
    let mut links = HashMap::new();
    let mut targets = HashSet::new();
    for a in assets {
        let last = operational_event(a["history"].as_array().unwrap()).unwrap();
        if let Some(replacement) = last["replacementId"].as_str() {
            let id = text(a, "id")?;
            if !ids.contains(replacement) || !targets.insert(replacement) {
                return Err("A replacement must identify distinct equipment in this register.".into());
            }
            links.insert(id, replacement);
        }
    }
    let mut checked = HashSet::new();
    for &start in links.keys() {
        let mut visited = HashSet::new();
        let mut item = start;
        while let Some(&next) = links.get(item) {
            if checked.contains(item) {
                break;
            }
            if !visited.insert(item) {
                return Err("Equipment replacements cannot form a cycle.".into());
            }
            item = next;
        }
        checked.extend(visited);
    }
    Ok(())
}

#[wasm_bindgen]
pub struct Register {
    assets: Vec<Value>,
}

#[wasm_bindgen]
impl Register {
    #[wasm_bindgen(constructor)]
    pub fn open(encoded: &str) -> Result<Register, String> {
        let assets: Vec<Value> =
            serde_json::from_str(encoded).map_err(|_| "Invalid Asset Register project.")?;
        validate(&assets)?;
        validate_replacements(&assets)?;
        Ok(Register { assets })
    }

    pub fn snapshot(&self) -> String {
        Value::Array(self.assets.clone()).to_string()
    }

    pub fn apply(&mut self, id: &str, kind: &str, encoded: &str, at: &str) -> Result<(), String> {
        let mut fields: Value =
            serde_json::from_str(encoded).map_err(|_| "Invalid equipment fields.")?;
        let index = self.assets.iter().position(|a| a["id"] == id);
        let mut item = match (kind, index) {
            ("register", None) if !id.is_empty() => json!({"id":id,"history":[],"attachments":[]}),
            ("register", _) | (_, None) => return Err("Invalid equipment selection.".into()),
            (_, Some(i)) => self.assets[i].clone(),
        };
        if matches!(kind, "edit" | "register") {
            let name = text(&fields, "name")?.trim();
            if name.is_empty() {
                return Err("Enter an equipment name.".into());
            }
            let serial = text(&fields, "serial")?.trim();
            if !serial.is_empty()
                && self.assets.iter().any(|a| {
                    a["id"] != id
                        && a["serial"]
                            .as_str()
                            .is_some_and(|s| s.trim().to_lowercase() == serial.to_lowercase())
                })
            {
                return Err("That serial number is already registered.".into());
            }
            item["name"] = json!(name);
            item["serial"] = json!(serial);
            item["location"] = json!(text(&fields, "location")?.trim());
        }
        if kind == "attach" {
            item["attachments"]
                .as_array_mut()
                .ok_or("Invalid attachments.")?
                .push(fields);
        } else if kind != "edit" {
            let history = item["history"].as_array_mut().ok_or("Invalid history.")?;
            let previous = operational_event(history);
            if kind == "loss" && fields.get("followUp").is_none() {
                fields["followUp"] = previous.filter(|event| event["kind"] == "assign")
                    .map(|event| event["person"].clone()).unwrap_or(Value::Null);
            }
            if kind == "replace" {
                let target = &fields["replacementId"];
                let usable = self.assets.iter().any(|asset|
                    asset["id"] == *target && asset["id"] != id && operational_event(asset["history"].as_array().unwrap())
                        .and_then(|event| event["kind"].as_str()).is_some_and(available));
                let already_used = self.assets.iter().any(|asset|
                    asset["history"].as_array().unwrap().iter().any(|event| event["replacementId"] == *target));
                if !usable || already_used {
                    return Err("Choose available equipment that has not already replaced another item.".into());
                }
            }
            let next = next_event(previous, current_site(history), kind, &fields, at)?;
            history.push(next);
            if kind == "transfer" {
                item["location"] = json!(text(&fields, "location")?.trim());
            }
        }
        validate(std::slice::from_ref(&item))?;
        match index {
            Some(i) => self.assets[i] = item,
            None => self.assets.push(item),
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const AT: &str = "2026-11-01T12:00:00.000Z";
    #[test]
    fn saved_register_reopens_and_failed_edits_are_atomic() {
        let mut r = Register::open("[]").unwrap();
        r.apply(
            "meter",
            "register",
            r#"{"name":"Meter","serial":"m-1","location":"Shelf","condition":"Good","note":""}"#,
            AT,
        )
        .unwrap();
        r.apply(
            "meter",
            "assign",
            r#"{"person":"Holder","condition":"Good","note":"","due":"2028-02-29"}"#,
            AT,
        )
        .unwrap();
        let before = r.snapshot();
        assert!(
            r.apply(
                "meter",
                "assign",
                r#"{"person":"Other","condition":"Fair","note":""}"#,
                AT
            )
            .is_err()
        );
        assert_eq!(before, r.snapshot());
        r.apply(
            "meter",
            "return",
            r#"{"condition":"Fair","note":"case marked"}"#,
            AT,
        )
        .unwrap();
        r.apply(
            "meter",
            "attach",
            r#"{"id":"f","name":"sample","size":1,"type":"text/plain","data":"YQ=="}"#,
            AT,
        )
        .unwrap();
        let saved = r.snapshot();
        let reopened = Register::open(&saved).unwrap();
        assert_eq!(reopened.snapshot(), saved);
        assert_eq!(reopened.assets[0]["history"][2]["person"], "Holder");
        assert!(Register::open(&saved.replace("YQ==", "%%%")).is_err());
    }

    #[test]
    fn equipment_loss_repair_and_retirement_are_replayed_and_guarded() {
        let mut register = Register::open("[]").unwrap();
        let reason = r#"{"condition":"Fair","note":"Condition was inspected"}"#;
        register
            .apply(
                "unit",
                "register",
                r#"{"name":"Unit","serial":"U-1","location":"Depot","condition":"Good","note":""}"#,
                AT,
            )
            .unwrap();
        register
            .apply(
                "unit",
                "assign",
                r#"{"person":"Test holder","condition":"Good","note":"","due":"2026-10-31"}"#,
                AT,
            )
            .unwrap();
        assert!(register.apply("unit", "repair", reason, AT).is_err());
        let checked_out = register.snapshot();
        assert!(
            register
                .apply("unit", "loss", r#"{"condition":"Fair","note":""}"#, AT)
                .is_err()
        );
        assert_eq!(register.snapshot(), checked_out);
        register.apply("unit", "loss", reason, AT).unwrap();
        assert!(register.apply("unit", "assign", reason, AT).is_err());
        register.apply("unit", "recover", reason, AT).unwrap();
        register.apply("unit", "repair", reason, AT).unwrap();
        register.apply("unit", "repaired", reason, AT).unwrap();
        register.apply("unit", "retire", reason, AT).unwrap();
        let retired = register.snapshot();
        assert!(register.apply("unit", "recover", reason, AT).is_err());
        assert_eq!(register.snapshot(), retired);
        let reopened = Register::open(&retired).unwrap();
        assert_eq!(reopened.assets[0]["history"][2]["person"], "Test holder");
        assert_eq!(reopened.assets[0]["history"][6]["kind"], "retire");
        let impossible = retired.replacen(r#""kind":"recover""#, r#""kind":"return""#, 1);
        assert!(Register::open(&impossible).is_err());
    }

    #[test]
    fn register_checks_serials_with_whitespace_from_imports() {
        let mut register = Register::open("[]").unwrap();
        let fields = json!({"name":"Scanner","serial":"ABC1","location":"Shelf","condition":"Good","note":""});
        register.apply("first", "register", &fields.to_string(), AT).unwrap();
        let mut exported = register.assets.clone();
        exported[0]["serial"] = json!("\u{a0}ABC1\t");
        let mut imported = Register::open(&json!(exported).to_string()).unwrap();
        let before = imported.snapshot();
        assert!(imported.apply("second", "register", &fields.to_string(), AT).is_err());
        assert_eq!(imported.snapshot(), before);
    }

    #[test]
    fn transfers_replay_as_available_and_pin_the_loan_calendar() {
        let tokyo = json!({"id":"tokyo","name":"Tokyo","zone":"Asia/Tokyo"});
        let west = json!({"id":"west","name":"Los Angeles","zone":"America/Los_Angeles"});
        let mut register = Register::open("[]").unwrap();
        let first = json!({"name":"Unit","serial":"1","location":"Tokyo shelf","site":tokyo,
            "condition":"Good","note":""});
        register
            .apply("unit", "register", &first.to_string(), AT)
            .unwrap();
        let movement =
            json!({"site":west,"location":"Cabinet","note":"Move inventory","condition":"Good"});
        register
            .apply("unit", "transfer", &movement.to_string(), AT)
            .unwrap();
        assert!(
            register
                .apply("unit", "transfer", &movement.to_string(), AT)
                .is_err()
        );
        let assign = json!({"person":"Holder","due":"2026-11-01","condition":"Good","note":""});
        register
            .apply("unit", "assign", &assign.to_string(), AT)
            .unwrap();
        let reverse =
            json!({"site":tokyo,"location":"Shelf","note":"Reverse move","condition":"Good"});
        assert!(
            register
                .apply("unit", "transfer", &reverse.to_string(), AT)
                .is_err()
        );
        let saved = register.snapshot();
        let mut invalid: Value = serde_json::from_str(&saved).unwrap();
        invalid[0]["history"][1]["from_site"] = west;
        assert!(Register::open(&invalid.to_string()).is_err());
        let reopened = Register::open(&saved).unwrap();
        assert_eq!(reopened.assets[0]["location"], "Cabinet");
        assert_eq!(
            reopened.assets[0]["history"][2]["site"]["zone"],
            "America/Los_Angeles"
        );
    }
}
