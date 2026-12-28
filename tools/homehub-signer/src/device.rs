use idevice::{
    IdeviceService,
    installation_proxy::InstallationProxyClient,
    misagent::MisagentClient,
    provider::UsbmuxdProvider,
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection},
};
use plist::Value;
use std::time::{SystemTime, UNIX_EPOCH};

const BASE: &str = "ru.homehub.calendar.ios.";
pub struct Phone {
    pub provider: UsbmuxdProvider,
    pub team: String,
    pub expires: u64,
    pub build: u64,
}

pub fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn team_id(bundle: &str) -> Option<&str> {
    let team = bundle.strip_prefix(BASE)?;
    (team.len() == 10
        && team
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()))
    .then_some(team)
}

// misagent возвращает CMS с вложенным XML. Используем только метаданные профиля.
fn expiration(data: &[u8], expected: &str, device: &str) -> Option<u64> {
    let start = data.windows(5).position(|w| w == b"<?xml")?;
    let xml = &data[start..];
    let end = xml.windows(8).position(|w| w == b"</plist>")? + 8;
    let profile = Value::from_reader_xml(&xml[..end]).ok()?;
    let profile = profile.as_dictionary()?;
    let id = profile
        .get("Entitlements")?
        .as_dictionary()?
        .get("application-identifier")?
        .as_string()?;
    let team = expected.split_once('.')?.0;
    let contains = |key: &str, value: &str| {
        profile
            .get(key)
            .and_then(Value::as_array)
            .is_some_and(|items| items.iter().any(|entry| entry.as_string() == Some(value)))
    };
    if id != expected
        || !contains("TeamIdentifier", team)
        || !contains("ProvisionedDevices", device)
    {
        return None;
    }
    let stamp: SystemTime = profile.get("ExpirationDate")?.as_date()?.into();
    Some(stamp.duration_since(UNIX_EPOCH).ok()?.as_secs())
}

pub async fn inspect(bound: Option<&str>) -> Result<Phone, &'static str> {
    let mut mux = UsbmuxdConnection::default()
        .await
        .map_err(|_| "Нет связи с usbmuxd")?;
    let devices = mux
        .get_devices()
        .await
        .map_err(|_| "Не удалось получить устройства")?;
    let mut found = devices.iter().filter(|d| {
        matches!(d.connection_type, Connection::Network(_)) && bound.is_none_or(|id| id == d.udid)
    });
    let dev = found.next().ok_or("iPhone недоступен по Wi-Fi")?;
    if found.next().is_some() {
        return Err("Найдено несколько iPhone. Для привязки оставьте один.");
    }
    let provider = dev.to_provider(
        UsbmuxdAddr::from_env_var().map_err(|_| "Ошибка адреса")?,
        "HomeHub Signer",
    );
    let mut client = InstallationProxyClient::connect(&provider)
        .await
        .map_err(|_| "Разблокируйте iPhone")?;
    let apps = client
        .get_apps(Some("User"), None)
        .await
        .map_err(|_| "Нет доступа к списку приложений")?;
    let mut matches = apps
        .iter()
        .filter_map(|(bundle, app)| Some((team_id(bundle)?, bundle, app)));
    let (team, bundle, app) = matches.next().ok_or("Календарь не найден")?;
    if matches.next().is_some() {
        return Err("Найдено несколько календарей");
    }
    let build = app
        .as_dictionary()
        .and_then(|a| a.get("CFBundleVersion"))
        .and_then(Value::as_string)
        .and_then(|s| s.parse().ok())
        .ok_or("Неизвестный номер сборки")?;
    let mut agent = MisagentClient::connect(&provider)
        .await
        .map_err(|_| "Нет доступа к профилям")?;
    let expected = format!("{team}.{bundle}");
    let profiles = agent.copy_all().await.map_err(|_| "Профили недоступны")?;
    let expires = profiles
        .iter()
        .filter_map(|p| expiration(p, &expected, &dev.udid))
        .max()
        .ok_or("Не найден профиль календаря")?;
    Ok(Phone {
        provider,
        team: team.into(),
        expires,
        build,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exact_app() {
        assert_eq!(
            team_id("ru.homehub.calendar.ios.ABCDE12345"),
            Some("ABCDE12345")
        );
        assert!(team_id("ru.homehub.calendar.ios.ABCDE12345.widget").is_none());
        assert!(team_id("other.ABCDE12345").is_none());
    }
    #[test]
    fn matches_profile() {
        let xml=br#"header<?xml version="1.0"?><plist version="1.0"><dict><key>Entitlements</key><dict><key>application-identifier</key><string>A.test</string></dict><key>TeamIdentifier</key><array><string>A</string></array><key>ProvisionedDevices</key><array><string>phone</string></array><key>ExpirationDate</key><date>2027-01-01T00:00:00Z</date></dict></plist>tail"#;
        assert_eq!(expiration(xml, "A.test", "phone"), Some(1798761600));
        assert_eq!(expiration(xml, "B.test", "phone"), None);
        assert_eq!(expiration(b"bad", "A.test", "phone"), None);
        assert_eq!(expiration(xml, "A.test", "other"), None);
    }
}
