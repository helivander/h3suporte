//! Instalar e remover programas e certificados da máquina atendida sem abrir a tela: o técnico usa uma conexão
//! de arquivos e as ações do `H3Action` com o prefixo `g-`.

use base::message_proto::*;
use serde_json::Value;
use std::{
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

pub const PREFIXO: &str = "g-";
const BLOCO: usize = 512 * 1024;
const LIMITE_ARQUIVO: u64 = 1024 * 1024 * 1024;
const PRAZO: Duration = Duration::from_secs(20 * 60);
const LOJAS: [&str; 4] = ["Root", "CA", "My", "TrustedPublisher"];

const PROGRAMAS: &str = r#"$k='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$l=@(Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object {$_.DisplayName -and $_.SystemComponent -ne 1 -and ($_.UninstallString -or $_.QuietUninstallString)} | Sort-Object DisplayName | ForEach-Object {[pscustomobject]@{chave=($_.PSPath -replace '^.*?::','');nome=[string]$_.DisplayName;versao=[string]$_.DisplayVersion;editor=[string]$_.Publisher}})
ConvertTo-Json -InputObject $l -Compress"#;

const CERTIFICADOS: &str = r#"$l=@(foreach($loja in 'My','Root','CA','TrustedPublisher'){Get-ChildItem "Cert:\LocalMachine\$loja" | ForEach-Object {[pscustomobject]@{loja=$loja;digital=$_.Thumbprint;nome=$_.Subject;validade=$_.NotAfter.ToString('dd/MM/yyyy')}}})
ConvertTo-Json -InputObject $l -Compress"#;

const DESINSTALAR: &str = r#"$p=Get-ItemProperty -LiteralPath "Registry::$env:H3_CHAVE"
$id=Split-Path $env:H3_CHAVE -Leaf
if($p.WindowsInstaller -eq 1 -and $id -match '^\{[0-9A-Fa-f-]{36}\}$'){$c="msiexec.exe /x $id /qn /norestart"}
elseif($p.QuietUninstallString){$c=$p.QuietUninstallString}
elseif($env:H3_PARAMETROS){$c="$($p.UninstallString) $env:H3_PARAMETROS"}
else{throw 'Este programa não informa desinstalação silenciosa. Informe os parâmetros (por exemplo /S ou /VERYSILENT).'}
$r=Start-Process cmd.exe -ArgumentList "/s /c `"$c`"" -Wait -PassThru -WindowStyle Hidden
if($r.ExitCode -notin 0,3010){throw "O desinstalador terminou com o código $($r.ExitCode)."}"#;

const CERT_INSTALAR: &str = r#"$loja="Cert:\LocalMachine\$env:H3_LOJA"
if($env:H3_ARQUIVO -match '\.(pfx|p12)$'){
$s=New-Object Security.SecureString
foreach($c in "$env:H3_SENHA".ToCharArray()){$s.AppendChar($c)}
Import-PfxCertificate -FilePath $env:H3_ARQUIVO -CertStoreLocation $loja -Password $s | Out-Null
}else{Import-Certificate -FilePath $env:H3_ARQUIVO -CertStoreLocation $loja | Out-Null}"#;

const CERT_REMOVER: &str =
    r#"Remove-Item -LiteralPath "Cert:\LocalMachine\$env:H3_LOJA\$env:H3_DIGITAL""#;

fn pedido(nome: &str, arg: String, data: Vec<u8>) -> Message {
    let mut misc = Misc::new();
    misc.set_h3_action(H3Action {
        name: nome.to_owned(),
        arg,
        data: data.into(),
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

/// Lado do técnico: `json` tem `acao`, os argumentos dela e, quando há arquivo, o `caminho` local, que segue
/// em blocos antes da ação.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn enviar<T: crate::ui_session_interface::InvokeUiSession>(
    sessao: crate::ui_session_interface::Session<T>,
    json: String,
) {
    use crate::client::{Data, Interface};
    std::thread::spawn(move || {
        let falhar = |erro: String| {
            let texto = serde_json::json!({ "erro": erro, "valor": "" }).to_string();
            sessao.msgbox("h3-gerenciar", "g-arquivo", &texto, "");
        };
        let Ok(mut v) = serde_json::from_str::<Value>(&json) else {
            return falhar("Pedido inválido.".to_owned());
        };
        let acao = v["acao"].as_str().unwrap_or_default().to_owned();
        if let Some(caminho) = v["caminho"].as_str().map(PathBuf::from) {
            let nome = caminho
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default();
            let lido = (|| -> std::io::Result<()> {
                let mut arquivo = fs::File::open(&caminho)?;
                if arquivo.metadata()?.len() > LIMITE_ARQUIVO {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::Other,
                        "o arquivo passa de 1 GB",
                    ));
                }
                let mut bloco = vec![0; BLOCO];
                let mut inicio = true;
                loop {
                    let n = arquivo.read(&mut bloco)?;
                    if n == 0 {
                        return Ok(());
                    }
                    let arg = serde_json::json!({ "nome": nome, "inicio": inicio }).to_string();
                    sessao.send(Data::Message(pedido("g-arquivo", arg, bloco[..n].to_vec())));
                    inicio = false;
                }
            })();
            if let Err(e) = lido {
                return falhar(format!("Não foi possível ler o arquivo: {e}"));
            }
            v["arquivo"] = Value::String(nome);
        }
        sessao.send(Data::Message(pedido(&acao, v.to_string(), Vec::new())));
    });
}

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

/// Pasta ao lado do executável instalado: só administradores escrevem nela, então ninguém troca o arquivo
/// entre o envio e a execução como SYSTEM.
fn pasta(conexao: i32) -> Result<PathBuf, String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let raiz = exe.parent().ok_or("Pasta do programa não encontrada.")?;
    Ok(raiz.join("h3-temp").join(conexao.to_string()))
}

fn nome_seguro(nome: &str) -> Result<&str, String> {
    let ruim = |c: char| c.is_control() || r#"<>:"/\|?*"#.contains(c);
    if nome.is_empty() || nome.starts_with('.') || nome.chars().any(ruim) {
        return Err("Nome de arquivo inválido.".to_owned());
    }
    Ok(nome)
}

/// Lado da máquina atendida: grava um bloco do arquivo enviado.
pub fn receber(conexao: i32, arg: &str, data: &[u8]) -> Result<(), String> {
    let v: Value = serde_json::from_str(arg).map_err(|_| "Pedido inválido.".to_owned())?;
    let nome = nome_seguro(v["nome"].as_str().unwrap_or_default())?;
    let pasta = pasta(conexao)?;
    let falha = |e: std::io::Error| format!("Não foi possível gravar o arquivo: {e}");
    fs::create_dir_all(&pasta).map_err(falha)?;
    let inicio = v["inicio"].as_bool().unwrap_or(false);
    let mut arquivo = fs::OpenOptions::new()
        .write(true)
        // Só o primeiro bloco cria: depois de uma falha, os seguintes não montam um arquivo pela metade.
        .create(inicio)
        .append(!inicio)
        .truncate(inicio)
        .open(pasta.join(nome))
        .map_err(falha)?;
    let atual = arquivo.metadata().map_err(falha)?.len();
    if atual + data.len() as u64 > LIMITE_ARQUIVO {
        return Err("O arquivo passa de 1 GB.".to_owned());
    }
    arquivo.write_all(data).map_err(|e| {
        fs::remove_file(pasta.join(nome)).ok();
        falha(e)
    })
}

/// Apaga o que sobrou do envio quando a conexão acaba.
pub fn limpar(conexao: i32) {
    if let Ok(pasta) = pasta(conexao) {
        if pasta.exists() {
            if let Err(e) = fs::remove_dir_all(&pasta) {
                hbb_common::log::warn!("h3_gerenciar: sobra em {}: {e}", pasta.display());
            }
        }
    }
}

fn loja(v: &Value) -> Result<&str, String> {
    let loja = v["loja"].as_str().unwrap_or_default();
    LOJAS
        .iter()
        .find(|l| **l == loja)
        .copied()
        .ok_or_else(|| "Loja de certificados inválida.".to_owned())
}

fn digital(v: &Value) -> Result<&str, String> {
    let d = v["digital"].as_str().unwrap_or_default();
    if d.len() == 40 && d.chars().all(|c| c.is_ascii_hexdigit()) {
        Ok(d)
    } else {
        Err("Certificado inválido.".to_owned())
    }
}

fn chave(v: &Value) -> Result<&str, String> {
    let c = v["chave"].as_str().unwrap_or_default();
    let nas_desinstalacoes = [
        r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\",
        r"HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\",
    ]
    .iter()
    .any(|raiz| {
        c.strip_prefix(raiz)
            .is_some_and(|resto| !resto.is_empty() && !resto.contains('\\'))
    });
    if nas_desinstalacoes {
        Ok(c)
    } else {
        Err("Programa inválido.".to_owned())
    }
}

/// Executa sem janela, com prazo, e devolve a saída.
fn rodar(mut comando: Command, aceitos: &[i32]) -> Result<String, String> {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        comando.creation_flags(winapi::um::winbase::CREATE_NO_WINDOW);
    }
    let mut filho = comando
        .stdin(Stdio::null())
        .spawn()
        .map_err(|e| format!("Não foi possível executar: {e}"))?;
    fn ler(origem: Option<impl Read + Send + 'static>) -> std::thread::JoinHandle<String> {
        std::thread::spawn(move || {
            let mut bytes = Vec::new();
            if let Some(mut origem) = origem {
                origem.read_to_end(&mut bytes).ok();
            }
            String::from_utf8_lossy(&bytes).trim().to_owned()
        })
    }
    let saida = ler(filho.stdout.take());
    let erro = ler(filho.stderr.take());
    let limite = Instant::now() + PRAZO;
    let status = loop {
        match filho.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() < limite => std::thread::sleep(Duration::from_millis(300)),
            Ok(None) => {
                // /T leva junto o instalador que ficou parado esperando alguém clicar.
                Command::new("taskkill")
                    .args(["/T", "/F", "/PID", &filho.id().to_string()])
                    .status()
                    .ok();
                filho.kill().ok();
                return Err("Passou de 20 minutos e foi interrompido. Confira se os parâmetros silenciosos estão certos.".to_owned());
            }
            Err(e) => return Err(e.to_string()),
        }
    };
    let codigo = status.code().unwrap_or(-1);
    if aceitos.contains(&codigo) {
        return Ok(saida.join().unwrap_or_default());
    }
    let detalhe = erro.join().unwrap_or_default();
    Err(match detalhe.lines().next() {
        Some(linha) => linha.to_owned(),
        None => format!("Terminou com o código {codigo}."),
    })
}

fn powershell(script: &str, variaveis: &[(&str, &str)]) -> Result<String, String> {
    let mut comando = Command::new("powershell.exe");
    comando.args(["-NoProfile", "-NonInteractive", "-EncodedCommand"]);
    // Os valores vão por variável de ambiente para nunca serem interpretados como script.
    let completo = format!(
        "$ErrorActionPreference='Stop'\n$ProgressPreference='SilentlyContinue'\n[Console]::OutputEncoding=[Text.Encoding]::UTF8\ntry{{\n{script}\n}}catch{{[Console]::Error.WriteLine($_.Exception.Message);exit 1}}"
    );
    let utf16: Vec<u8> = completo.encode_utf16().flat_map(u16::to_le_bytes).collect();
    comando.arg(crate::encode64(utf16));
    comando
        .envs(variaveis.iter().copied())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    rodar(comando, &[0])
}

fn instalar(arquivo: &Path, parametros: &str) -> Result<String, String> {
    let extensao = arquivo
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    let comando = match extensao.as_str() {
        "msi" => {
            let mut c = Command::new("msiexec.exe");
            c.arg("/i").arg(arquivo).args(["/qn", "/norestart"]);
            com_parametros(c, parametros)
        }
        "exe" if !parametros.trim().is_empty() => com_parametros(Command::new(arquivo), parametros),
        "exe" => {
            return Err(
                "Informe os parâmetros de instalação silenciosa (por exemplo /S ou /VERYSILENT)."
                    .to_owned(),
            )
        }
        _ => return Err("Envie um arquivo .msi ou .exe.".to_owned()),
    };
    let mut comando = comando;
    // Sem canais de saída: um programa que o instalador deixa aberto os seguraria para sempre.
    comando.stdout(Stdio::null()).stderr(Stdio::null());
    // 3010: instalado, falta reiniciar.
    rodar(comando, &[0, 3010]).map(|_| String::new())
}

fn com_parametros(mut comando: Command, parametros: &str) -> Command {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        comando.raw_arg(parametros);
    }
    #[cfg(not(windows))]
    comando.args(parametros.split_whitespace());
    comando
}

/// Lado da máquina atendida. Bloqueia até terminar: chamar fora do laço da conexão.
pub fn executar(conexao: i32, nome: &str, arg: &str) -> Result<String, String> {
    let v: Value = serde_json::from_str(arg).map_err(|_| "Pedido inválido.".to_owned())?;
    let enviado = || -> Result<PathBuf, String> {
        let arquivo = nome_seguro(v["arquivo"].as_str().unwrap_or_default())?;
        Ok(pasta(conexao)?.join(arquivo))
    };
    let parametros = v["parametros"].as_str().unwrap_or_default();
    match nome {
        "g-programas" => powershell(PROGRAMAS, &[]),
        "g-certificados" => powershell(CERTIFICADOS, &[]),
        "g-instalar" => {
            let arquivo = enviado()?;
            let r = instalar(&arquivo, parametros);
            fs::remove_file(&arquivo).ok();
            r
        }
        "g-desinstalar" => powershell(
            DESINSTALAR,
            &[("H3_CHAVE", chave(&v)?), ("H3_PARAMETROS", parametros)],
        ),
        "g-cert-instalar" => {
            let loja = loja(&v)?;
            let arquivo = enviado()?;
            let r = powershell(
                CERT_INSTALAR,
                &[
                    ("H3_LOJA", loja),
                    ("H3_ARQUIVO", &arquivo.to_string_lossy()),
                    ("H3_SENHA", v["senha"].as_str().unwrap_or_default()),
                ],
            );
            fs::remove_file(&arquivo).ok();
            r
        }
        "g-cert-remover" => powershell(
            CERT_REMOVER,
            &[("H3_LOJA", loja(&v)?), ("H3_DIGITAL", digital(&v)?)],
        ),
        _ => Err("Ação desconhecida.".to_owned()),
    }
}

/// O que vai para a auditoria: nunca a senha do certificado.
pub fn auditoria(nome: &str, arg: &str) -> Value {
    let v: Value = serde_json::from_str(arg).unwrap_or_default();
    serde_json::json!({
        "h3_gerenciar": nome,
        "arquivo": v["arquivo"],
        "parametros": v["parametros"],
        "chave": v["chave"],
        "loja": v["loja"],
        "digital": v["digital"],
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn recusa_alvos_fora_do_permitido() {
        assert!(nome_seguro(r"..\x.exe").is_err());
        assert!(nome_seguro("c:x.exe").is_err());
        assert!(nome_seguro("Instalador 1.0.exe").is_ok());
        assert!(chave(&json!({"chave": r"HKEY_LOCAL_MACHINE\SOFTWARE\Outra"})).is_err());
        assert!(chave(&json!({"chave": r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\7-Zip"})).is_ok());
        assert!(loja(&json!({"loja": r"Root\.."})).is_err());
        assert!(digital(&json!({"digital": "*"})).is_err());
    }

    #[test]
    fn senha_fica_fora_da_auditoria() {
        let a = auditoria("g-cert-instalar", r#"{"loja":"My","senha":"segredo"}"#);
        assert!(!a.to_string().contains("segredo"));
    }
}
