//! Ações do menu lateral da sessão que precisam do computador acessado: plano de fundo, reiniciar e recuperar o
//! agente, trazer a área de transferência e gerar o convite para um segundo técnico.

use base::message_proto::*;

const CONVITE: &str = "convite";
const DIAGNOSTICO: &str = "diagnostico";

/// Lado do técnico: pedido enviado pela conexão já autenticada.
pub fn pedido(nome: &str) -> Message {
    let mut misc = Misc::new();
    misc.set_h3_action(H3Action {
        name: nome.to_owned(),
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

/// Lado do técnico: envia a área de transferência local, mesmo com a sincronização parada.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn enviar_copia<T: crate::ui_session_interface::InvokeUiSession>(
    sessao: crate::ui_session_interface::Session<T>,
) {
    use crate::client::{Data, Interface};
    std::thread::spawn(move || {
        let peer = sessao
            .lc
            .read()
            .unwrap()
            .peer_info
            .as_ref()
            .map(|pi| (pi.version.clone(), pi.platform.clone()));
        let Some((versao, plataforma)) = peer else {
            return;
        };
        match crate::clipboard::get_current_clipboard_msg(
            &versao,
            &plataforma,
            crate::clipboard::ClipboardSide::Client,
        ) {
            Some(msg) => sessao.send(Data::Message(msg)),
            None => sessao.msgbox(
                "custom-nook-nocancel-hasclose-info",
                "H3 Suporte",
                "A área de transferência deste computador está vazia.",
                "",
            ),
        }
    });
}

/// Lado do técnico: resposta do computador acessado.
pub fn responder<T: crate::ui_session_interface::InvokeUiSession>(
    sessao: &crate::ui_session_interface::Session<T>,
    r: H3ActionResult,
) {
    use crate::client::Interface;
    let avisar = |tipo: &str, texto: &str| sessao.msgbox(tipo, "H3 Suporte", texto, "");
    if r.name.starts_with(crate::h3_gerenciar::PREFIXO) {
        let texto = serde_json::json!({ "erro": r.error, "valor": r.value }).to_string();
        sessao.msgbox("h3-gerenciar", &r.name, &texto, "");
    } else if r.name == DIAGNOSTICO {
        let texto = serde_json::json!({ "erro": r.error, "valor": r.value }).to_string();
        sessao.msgbox("h3-diagnostico", &r.name, &texto, "");
    } else if !r.error.is_empty() {
        avisar("custom-nook-nocancel-hasclose-error", &r.error);
    } else if r.name == CONVITE {
        let convite = format!(
            "Convite H3 Suporte\nID: {}\nSenha: {}",
            sessao.lc.read().unwrap().get_id(),
            r.value
        );
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        crate::clipboard::update_clipboard(
            vec![Clipboard {
                content: convite.clone().into_bytes().into(),
                format: ClipboardFormat::Text.into(),
                ..Default::default()
            }],
            crate::clipboard::ClipboardSide::Client,
        );
        avisar(
            "custom-nook-nocancel-hasclose-info",
            &format!("Convite copiado. Envie ao convidado:\n\n{convite}"),
        );
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn resultado(nome: &str, resultado: Result<String, String>) -> Message {
    let (value, error) = match resultado {
        Ok(valor) => (valor, String::new()),
        Err(erro) => (String::new(), erro),
    };
    let mut misc = Misc::new();
    misc.set_h3_action_result(H3ActionResult {
        name: nome.to_owned(),
        error,
        value,
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

/// Lado do computador acessado: senha de uso único atual, para o convite.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn convite() -> Result<String, String> {
    use hbb_common::password_security as senha;
    if !senha::temporary_enabled() {
        return Err("A senha de uso único está desativada nesta máquina.".to_owned());
    }
    Ok(senha::temporary_password())
}

/// Lado do computador acessado: coleta telemetria leve do sistema em JSON sem abrir terminal.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn diagnostico() -> Result<String, String> {
    use hbb_common::sysinfo::{Disks, System};

    const MB: u64 = 1024 * 1024;
    let mut sys = System::new();
    sys.refresh_memory();
    sys.refresh_cpu();
    let discos_sys = Disks::new_with_refreshed_list();

    let cpu = sys
        .cpus()
        .first()
        .map(|c| c.brand().trim().to_owned())
        .unwrap_or_default();
    let sistema = sys
        .long_os_version()
        .unwrap_or_else(|| sys.distribution_id());

    let discos: Vec<serde_json::Value> = discos_sys
        .iter()
        .filter(|d| d.total_space() > 0)
        .map(|d| {
            serde_json::json!({
                "nome": d.name().to_string_lossy(),
                "montagem": d.mount_point().to_string_lossy(),
                "sistema_arquivos": d.file_system().to_string_lossy(),
                "total_mb": d.total_space() / MB,
                "livre_mb": d.available_space() / MB,
            })
        })
        .collect();

    let redes: Vec<serde_json::Value> = default_net::get_interfaces()
        .into_iter()
        .filter(|iface| !iface.is_loopback())
        .flat_map(|iface| {
            let nome = iface.name;
            iface.ipv4.into_iter().map(move |ipv4| {
                serde_json::json!({
                    "interface": nome,
                    "ip": ipv4.addr.to_string(),
                })
            })
        })
        .collect();

    #[cfg(windows)]
    let servico_instalado = crate::platform::is_installed();
    #[cfg(not(windows))]
    let servico_instalado = false;

    let payload = serde_json::json!({
        "hostname": crate::hostname(),
        "usuario": crate::platform::get_active_username(),
        "sistema": sistema.trim(),
        "versao_agente": crate::VERSION,
        "uptime_seg": sys.uptime(),
        "cpu": cpu,
        "cpu_nucleos": num_cpus::get(),
        "cpu_nucleos_fisicos": num_cpus::get_physical(),
        "ram_total_mb": sys.total_memory() / MB,
        "ram_usada_mb": sys.used_memory() / MB,
        "ram_disponivel_mb": sys.available_memory() / MB,
        "discos": discos,
        "redes": redes,
        "servico_instalado": servico_instalado,
        "elevado": crate::platform::is_root(),
    });

    serde_json::to_string(&payload).map_err(|e| format!("Erro ao serializar diagnóstico: {e}"))
}

/// Lado do computador acessado: para e inicia o serviço por um processo à parte, que sobrevive à parada.
#[cfg(windows)]
pub fn reiniciar_servico() -> Result<String, String> {
    use std::os::windows::process::CommandExt;
    if !crate::platform::is_installed() {
        return Err("O agente desta máquina não está instalado como serviço.".to_owned());
    }
    let servico = crate::get_app_name();
    std::process::Command::new("cmd")
        .args(["/c", "ping", "-n", "3", "127.0.0.1", ">nul", "&"])
        .args(["net", "stop", &servico, "&", "net", "start", &servico])
        .creation_flags(winapi::um::winbase::CREATE_NO_WINDOW)
        .spawn()
        .map(|_| String::new())
        .map_err(|e| format!("Não foi possível reiniciar o serviço: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pedido_e_resultado_preservam_campos() {
        let msg = pedido("diagnostico");
        let Some(message::Union::Misc(misc)) = msg.union else {
            panic!("esperado Misc");
        };
        let Some(misc::Union::H3Action(acao)) = misc.union else {
            panic!("esperado H3Action");
        };
        assert_eq!(acao.name, "diagnostico");

        let ok = resultado("diagnostico", Ok("{\"ok\":true}".to_owned()));
        let Some(message::Union::Misc(misc_ok)) = ok.union else {
            panic!("esperado Misc ok");
        };
        let Some(misc::Union::H3ActionResult(res_ok)) = misc_ok.union else {
            panic!("esperado H3ActionResult ok");
        };
        assert_eq!(res_ok.name, "diagnostico");
        assert_eq!(res_ok.value, "{\"ok\":true}");
        assert!(res_ok.error.is_empty());

        let err = resultado("diagnostico", Err("falhou".to_owned()));
        let Some(message::Union::Misc(misc_err)) = err.union else {
            panic!("esperado Misc err");
        };
        let Some(misc::Union::H3ActionResult(res_err)) = misc_err.union else {
            panic!("esperado H3ActionResult err");
        };
        assert_eq!(res_err.name, "diagnostico");
        assert!(res_err.value.is_empty());
        assert_eq!(res_err.error, "falhou");
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn diagnostico_serializa_telemetria_basica() {
        let json = diagnostico().expect("diagnostico deve retornar JSON");
        let v: serde_json::Value = serde_json::from_str(&json).expect("JSON válido");
        assert!(v["hostname"].is_string());
        assert!(v["sistema"].is_string());
        assert!(v["versao_agente"].is_string());
        assert!(v["uptime_seg"].is_u64());
        assert!(v["ram_total_mb"].as_u64().unwrap_or(0) > 0);
        assert!(v["discos"].is_array());
        assert!(v["redes"].is_array());
    }
}
