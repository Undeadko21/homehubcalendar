use crate::device::Phone;
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::developer_session::DeveloperSession,
    sideload::{
        SideloaderBuilder,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        keyring_storage::KeyringStorage,
        storage::SideloadingStorage,
    },
};
use std::io::{IsTerminal, Write};
use zeroize::Zeroizing;

fn normalize_code(input: &str) -> Option<String> {
    let digits: String = input
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .collect();
    (digits.len() == 6 && digits.bytes().all(|c| c.is_ascii_digit())).then_some(digits)
}

#[test]
fn formatted_code() {
    assert_eq!(normalize_code(" 012 345 ").as_deref(), Some("012345"));
    assert_eq!(normalize_code("012-345").as_deref(), Some("012345"));
    assert!(normalize_code("12345").is_none());
    assert!(normalize_code("123a56").is_none());
}

const SERVICE: &str = "ru.homehub.signer";
const ACCOUNT: &str = "signing-login";
const KEY_ERR: &str = "Проверьте доступ HomeHub Signer к Связке ключей.";
fn storage() -> KeyringStorage {
    KeyringStorage::new(SERVICE.into())
}

pub fn forget() -> Result<(), &'static str> {
    storage().delete(ACCOUNT).map_err(|_| KEY_ERR)?;
    Ok(())
}

pub async fn perform(phone: &Phone, mode: &str) -> Result<(), &'static str> {
    let auto = mode == "auto";
    let setup = mode == "setup";
    if !auto && !std::io::stdin().is_terminal() {
        return Err("Для входа нужен Терминал.");
    }
    let login = if auto {
        Zeroizing::new(
            storage()
                .retrieve(ACCOUNT)
                .map_err(|_| KEY_ERR)?
                .ok_or("Вход не настроен.")?,
        )
    } else {
        let user = rpassword::prompt_password("Apple ID для текущей подписи (ввод скрыт): ")
            .map_err(|_| "Нет ввода")?;
        let pw = Zeroizing::new(
            rpassword::prompt_password("Пароль Apple (ввод скрыт): ").map_err(|_| "Нет ввода")?,
        );
        if user.trim().is_empty() || pw.is_empty() {
            return Err("Пустые данные");
        }
        Zeroizing::new(format!("{}\n{}", user.trim().to_lowercase(), pw.as_str()))
    };
    let (email, password) = login.split_once('\n').ok_or(KEY_ERR)?;
    let _ = rustls::crypto::ring::default_provider().install_default();
    isideload::init().map_err(|_| "Не удалось запустить isideload")?;
    let provider = RemoteV3AnisetteProvider::default_provider()
        .map_err(|_| "Anisette недоступен")?
        .set_storage(Box::new(storage()));
    let prompted = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let seen = prompted.clone();
    let mut account = AppleAccount::builder(email)
        .anisette_provider(provider)
        .login(password, move |params: TwoFactorCallbackParams| {
            let repeated = seen.swap(true, std::sync::atomic::Ordering::Relaxed);
            async move {
                if auto || repeated {
                    if repeated && !auto {
                        eprintln!("Apple повторно запросила подтверждение. Попытка остановлена.");
                    }
                    return Ok(TwoFactorCallbackResponse::Abort);
                }
                if params.sms {
                    eprintln!("Ожидается код из SMS.");
                }
                loop {
                    let raw = Zeroizing::new(
                        rpassword::prompt_password("Код Apple (6 цифр, пусто — отменить): ")
                            .unwrap_or_default(),
                    );
                    if raw.trim().is_empty() {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    }
                    if let Some(code) = normalize_code(&raw) {
                        eprintln!("Проверяю код в Apple…");
                        return Ok(TwoFactorCallbackResponse::SubmitCode(code));
                    }
                    eprintln!("Нужно ровно 6 цифр. Код не отправлен.");
                }
            }
        })
        .await
        .map_err(|error| {
            // Не печатать полный отчёт — он может содержать ответ сервера.
            if !auto {
                for node in error.iter_reports() {
                    if let Some(isideload::SideloadError::AuthWithMessage(code, _)) =
                        node.downcast_current_context::<isideload::SideloadError>()
                    {
                        eprintln!("Код ошибки Apple {code}");
                        break;
                    }
                }
            }
            if prompted.load(std::sync::atomic::Ordering::Relaxed) {
                "Вход остановлен на этапе двухфакторного подтверждения Apple."
            } else {
                "Не удалось выполнить начальный вход через Apple и Anisette."
            }
        })?;
    if !auto {
        eprintln!("Вход подтверждён. Проверяю доступ Apple Developer…");
    }
    let dev = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|_| "Недоступна учётная запись разработчика.")?;
    let mut signer = SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
        dev,
        email.into(),
    )
    .storage(Box::new(storage()))
    .machine_name("HomeHub Signer".into())
    .max_certs_behavior(MaxCertsBehavior::Error)
    .extensions_behavior(ExtensionsBehaviorSelection::Fixed(
        ExtensionsBehavior::ReuseMain,
    ))
    .build();
    let team = signer
        .get_team()
        .await
        .map_err(|_| "Не удалось проверить команду Apple.")?;
    if team.team_id != phone.team {
        return Err("Другая команда Apple. Установка отменена.");
    }
    if setup {
        eprintln!("Команда Apple совпадает. Сохраняю вход в Связке ключей…");
        storage().store(ACCOUNT, &login).map_err(|_| KEY_ERR)?;
        return Ok(());
    }
    // Устанавливаем только IPA, включённый в эту сборку утилиты.
    let mut file = tempfile::Builder::new()
        .suffix(".ipa")
        .tempfile()
        .map_err(|_| "Нет места для IPA")?;
    file.write_all(include_bytes!("../../../ios/release/HomeHub-Calendar.ipa"))
        .map_err(|_| "Ошибка записи IPA")?;
    signer.install_app(&phone.provider,file.path().into(),None::<fn(f32)->std::future::Ready<()>>,None)
        .await.map_err(|_|"Не удалось подписать или установить календарь. Проверьте лимит сертификатов и доступность iPhone.")?;
    Ok(())
}
