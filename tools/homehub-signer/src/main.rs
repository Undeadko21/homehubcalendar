mod device;
mod sign;

use device::{inspect, now};
use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
    time::Duration,
};
use tokio::time::timeout;

const DAY: u64 = 86400;
const IO: &str = "Не удалось прочитать или сохранить настройки.";
type Result<T> = std::result::Result<T, &'static str>;

fn notify(text: &str) {
    let _ = Command::new("/usr/bin/osascript")
        .args([
            "-e",
            "on run argv",
            "-e",
            "display notification (item 1 of argv) with title \"HomeHub Signer\"",
            "-e",
            "end run",
            text,
        ])
        .status();
}

fn write(path: &Path, text: &str) -> Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, text)
        .and_then(|_| fs::rename(tmp, path))
        .map_err(|_| IO)
}

fn due(expires: u64, clock: u64) -> bool {
    expires <= clock.saturating_add(3 * DAY)
}

fn auto_allowed(root: &Path) -> bool {
    matches!(root.join("pause").try_exists(), Ok(false)) && root.join("enabled").is_file()
}

fn reminder(root: &Path, text: &str) {
    let path = root.join("last-reminder");
    let last = fs::read_to_string(&path)
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
        .unwrap_or_default();
    if now().saturating_sub(last) >= DAY {
        notify(text);
        let _ = write(&path, &now().to_string());
    }
}

fn display(expires: u64) {
    let _ = Command::new("/bin/date")
        .args([
            "-r",
            &expires.to_string(),
            "+Подпись календаря до %d.%m.%Y %H:%M %z",
        ])
        .status();
}

async fn run(mode: &str, root: &Path) -> Result<()> {
    let _lock = {
        let f = fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(root.join("lock"))
            .map_err(|_| IO)?;
        f.try_lock().map_err(|_| "Уже запущено.")?;
        f
    };
    let config = root.join("phone");
    let pause = root.join("pause");
    let expiry = root.join("expires");
    if mode == "forget" {
        write(&pause, "disabled")?;
        let enabled = root.join("enabled");
        if enabled.try_exists().map_err(|_| IO)? {
            fs::remove_file(enabled).map_err(|_| IO)?;
        }
        sign::forget()?;
        println!("Автообновление отключено. Данные входа удалены.");
        return Ok(());
    }
    let bind = mode == "bind";
    if bind && config.exists() {
        return Err("Устройство уже выбрано.");
    }
    let (udid, team) = if bind {
        (String::new(), String::new())
    } else {
        let text = fs::read_to_string(&config).map_err(|_| "Сначала выполните bind.")?;
        let (id, t) = text.split_once('\n').ok_or(IO)?;
        (id.to_owned(), t.to_owned())
    };
    let phone = match timeout(
        Duration::from_secs(22),
        inspect((!bind).then_some(udid.as_str())),
    )
    .await
    {
        Ok(Ok(v)) => v,
        other => {
            if mode == "auto" {
                let last = fs::read_to_string(&expiry)
                    .ok()
                    .and_then(|v| v.parse::<u64>().ok())
                    .unwrap_or_default();
                if due(last, now()) {
                    reminder(
                        root,
                        "Проверьте Wi-Fi и разблокируйте iPhone. Срок подписи требует проверки.",
                    )
                }
            }
            if mode == "auto" {
                return Ok(());
            }
            return Err(match other {
                Ok(Err(message)) => message,
                _ => "Нет ответа от iPhone",
            });
        }
    };
    if bind {
        write(&config, &format!("{}\n{}", phone.provider.udid, phone.team))?;
    } else if phone.team != team {
        return Err("Команда разработчика изменилась.");
    }
    write(&expiry, &phone.expires.to_string())?;
    println!("iPhone по Wi-Fi. Сборка {}.", phone.build);
    display(phone.expires);
    if bind || mode == "status" || (mode == "auto" && !due(phone.expires, now())) {
        return Ok(());
    }
    if mode == "auto" && !auto_allowed(root) {
        return Err("Срок подписи близок. Нужен ручной запуск HomeHub Signer.");
    }
    let metadata: serde_json::Value =
        serde_json::from_str(include_str!("../../../ios/release/version.json")).map_err(|_| IO)?;
    if metadata["build"].as_u64() != Some(phone.build) {
        return Err("Номер сборки изменился. Установите актуальный Signer.");
    }
    // Предохранитель от повторных попыток входа после сбоя, сброса пароля или 2FA.
    write(&pause, "pending")?;
    timeout(Duration::from_secs(240), sign::perform(&phone, mode))
        .await
        .map_err(|_| "Время ожидания истекло.")??;
    if mode == "setup" {
        write(&root.join("enabled"), "yes")?;
        println!("Аккаунт проверен. Автоматический вход настроен.");
    } else {
        let mut verified = false;
        for _ in 0..5 {
            tokio::time::sleep(Duration::from_secs(3)).await;
            if let Ok(Ok(p)) = timeout(Duration::from_secs(15), inspect(Some(&udid))).await
                && p.build == phone.build
                && p.team == phone.team
                && p.expires > phone.expires
                && !due(p.expires, now())
            {
                write(&expiry, &p.expires.to_string())?;
                display(p.expires);
                verified = true;
                break;
            }
        }
        if !verified {
            return Err("Подтверждения продления нет. Проверьте status.");
        }
        notify("Новый срок подписи календаря подтверждён на iPhone.");
    }
    fs::remove_file(pause).map_err(|_| IO)?;
    Ok(())
}

#[tokio::main]
async fn main() {
    let mode = env::args().nth(1).unwrap_or_else(|| "status".into());
    if !matches!(
        mode.as_str(),
        "status" | "bind" | "auto" | "setup" | "renew" | "forget"
    ) {
        std::process::exit(2)
    }
    let root = PathBuf::from(env::var_os("HOME").expect("HOME"))
        .join("Library/Application Support/HomeHubSigner");
    if let Err(e) = run(&mode, &root).await {
        eprintln!("{e}");
        if mode == "auto" {
            reminder(&root, e)
        }
        std::process::exit(1)
    }
}

#[test]
fn renewal_window() {
    assert!(!due(3 * DAY + 1, 0));
    assert!(due(3 * DAY, 0));
    assert!(due(100, 101));
}

#[test]
fn explicit_opt_in_and_pause() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    assert!(!auto_allowed(root));
    write(&root.join("enabled"), "yes").unwrap();
    assert!(auto_allowed(root));
    write(&root.join("pause"), "pending").unwrap();
    assert!(!auto_allowed(root));
    fs::remove_file(root.join("enabled")).unwrap();
    fs::remove_file(root.join("pause")).unwrap();
    assert!(!auto_allowed(root));
}
