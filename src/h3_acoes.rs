//! Ações do menu lateral da sessão que precisam do computador acessado: plano de fundo, reiniciar e recuperar o
//! agente, trazer a área de transferência e gerar o convite para um segundo técnico.

use base::message_proto::*;

const CONVITE: &str = "convite";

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
