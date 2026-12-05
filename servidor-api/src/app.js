import { createCipheriv, createDecipheriv, createHash, randomBytes } from "node:crypto";
import { pipeline } from "node:stream/promises";
import { ErroCentral } from "./central.js";

const KB = 1024;
const LIMITE_CORPO = 64 * KB;
const LIMITE_CATALOGO = 2048 * KB;
const EQUIPE_CACHE_MS = 60_000;
const VISTO_INTERVALO_MS = 60_000;
// O app renova o acesso aberto a cada 60 s; sem renovação (app fechado à força) a vaga volta sozinha.
const ACESSO_VALIDADE_MS = 150_000;
const MAX_DISPOSITIVOS_CONTA = 200;
// O app manda heartbeat a cada poucos segundos, mas o servidor só grava o "visto" a cada VISTO_INTERVALO_MS.
const ONLINE_MS = 3 * 60_000;
const MAX_LIMITE_ENTRADAS = 50_000;
const MAX_EQUIPES = 10_000;
const MAX_VISTOS = 100_000;
const MAX_ACESSOS = 50_000;
const MAX_RECUSADAS_WEB = 10_000;
const CABECALHOS_SEGURANCA = {
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
  "referrer-policy": "no-referrer",
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** Token da sessão que a Central abre para a aba "Acesso remoto" do portal. */
const SESSAO_WEB = /^cw_[A-Za-z0-9_-]{20,128}$/;

const MENSAGENS = {
  CREDENCIAIS_INVALIDAS: "E-mail ou senha incorretos.",
  TOTP_INVALIDO: "Código de verificação incorreto.",
  TOTP_NAO_CONFIGURADO:
    "Sua assinatura exige verificação em duas etapas. Configure-a no portal do assinante antes de entrar.",
  CONTA_DESATIVADA: "Sua conta foi desativada pelo responsável pela assinatura.",
  CONTA_BLOQUEADA: "Conta bloqueada por tentativas erradas. Tente de novo em alguns minutos.",
  ASSINATURA_INATIVA: "A assinatura do H3 Suporte não está ativa. Regularize o pagamento ou fale com o responsável pela assinatura.",
  LIMITE_DISPOSITIVOS:
    "O limite de computadores do plano foi atingido. Remova um computador da conta ou aumente o plano.",
  MUITAS_TENTATIVAS: "Muitas tentativas. Aguarde alguns minutos e tente de novo.",
  CENTRAL_FORA: "Não foi possível falar com a central de licenças. Tente de novo em instantes.",
};

const hash = (texto) => createHash("sha256").update(texto).digest("hex");

class ErroHttp extends Error {
  constructor(status, mensagem) {
    super(mensagem);
    this.status = status;
  }
}

/** Remove entradas expiradas de um Map limitado e, se ainda passar do teto, descarta as mais antigas. */
export function limparExpirados(mapa, limite, expirado) {
  if (mapa.size < limite) return;
  for (const [k, v] of mapa) {
    if (expirado(v)) mapa.delete(k);
  }
  while (mapa.size >= limite) {
    const maisAntigo = mapa.keys().next().value;
    if (maisAntigo === undefined) break;
    mapa.delete(maisAntigo);
  }
}

/** Janela fixa em memória: `consumir(chave)` devolve false quando passou do limite. */
export function criarLimite(maximo, janelaMs, limite = MAX_LIMITE_ENTRADAS) {
  const contagem = new Map();
  return {
    consumir(chave, agora) {
      const atual = contagem.get(chave);
      if (!atual || atual.ate <= agora) {
        if (atual) contagem.delete(chave);
        limparExpirados(contagem, limite, (v) => v.ate <= agora);
        contagem.set(chave, { n: 1, ate: agora + janelaMs });
        return true;
      }
      atual.n += 1;
      return atual.n <= maximo;
    },
  };
}

function lerCorpo(req, limite) {
  return new Promise((resolve, reject) => {
    const partes = [];
    let tamanho = 0;
    let finalizado = false;
    req.on("data", (parte) => {
      if (finalizado) return;
      tamanho += parte.length;
      if (tamanho > limite) {
        finalizado = true;
        req.pause();
        reject(new ErroHttp(413, "Requisição grande demais."));
        return;
      }
      partes.push(parte);
    });
    req.on("end", () => {
      if (finalizado) return;
      finalizado = true;
      resolve(Buffer.concat(partes).toString("utf8"));
    });
    req.on("error", (err) => {
      if (finalizado) return;
      finalizado = true;
      reject(err);
    });
  });
}

async function lerJson(req, limite = LIMITE_CORPO) {
  const texto = await lerCorpo(req, limite);
  if (!texto.trim()) return {};
  try {
    const v = JSON.parse(texto);
    return v && typeof v === "object" && !Array.isArray(v) ? v : {};
  } catch {
    throw new ErroHttp(400, "JSON inválido.");
  }
}

function enviar(res, status, corpo) {
  const texto = typeof corpo === "string" ? corpo : JSON.stringify(corpo);
  res.writeHead(status, {
    "content-type": typeof corpo === "string" ? "text/plain; charset=utf-8" : "application/json; charset=utf-8",
    ...(status === 413 ? { connection: "close" } : {}),
    ...CABECALHOS_SEGURANCA,
  });
  res.end(texto);
}

const erro = (res, status, mensagem) => enviar(res, status, { error: mensagem });

/** Usuário no formato `UserPayload` do cliente (flutter/lib/common/hbbs/hbbs.dart). */
const usuario = (conta) => ({
  name: conta.email,
  display_name: conta.nome ?? "",
  email: conta.email,
  note: "",
  status: conta.ativo === false ? 0 : 1,
  is_admin: false,
});

/**
 * Usuário logado neste app: inclui as funções liberadas pelo plano da assinatura (Central). `null` = o produto não
 * separa por função (tudo liberado); lista = só essas. O app guarda em `user_info` e bloqueia o resto.
 */
const usuarioComPlano = (conta, assinatura) => ({
  ...usuario(conta),
  funcoes: Array.isArray(assinatura?.funcoes) ? assinatura.funcoes : null,
  papel: conta.papel ?? null,
  assinatura: resumoAssinatura(assinatura),
});

const inteiroOuNulo = (v) => (Number.isInteger(v) && v > 0 ? v : null);

/** Dados da assinatura que o app mostra na tela da conta (plano, estado, limites e fim da validade). */
const resumoAssinatura = (a) => ({
  plano: a?.plano?.nome ?? null,
  estado: a?.estado ?? null,
  limite_contas: inteiroOuNulo(a?.limiteContas),
  limite_dispositivos: inteiroOuNulo(a?.limiteDispositivos),
  limite_acessos: inteiroOuNulo(a?.limiteAcessos),
  fim_em: a?.fimEm ?? null,
  pago_ate: a?.pagoAte ?? null,
});

function paginar(url, lista) {
  const c = Number(url.searchParams.get("current"));
  const p = Number(url.searchParams.get("pageSize"));
  const atual = Number.isFinite(c) && c >= 1 ? Math.trunc(c) : 1;
  const tamanho = Number.isFinite(p) && p >= 1 ? Math.min(100, Math.trunc(p)) : 100;
  return { total: lista.length, data: lista.slice((atual - 1) * tamanho, atual * tamanho) };
}

/** AES-256-GCM; o par conta+dispositivo entra como dado autenticado, então uma linha não vale em outra. */
function cifrar(chave, senha, contexto) {
  const iv = randomBytes(12);
  const c = createCipheriv("aes-256-gcm", chave, iv);
  c.setAAD(Buffer.from(contexto));
  const dados = Buffer.concat([c.update(senha, "utf8"), c.final()]);
  return ["v1", iv, c.getAuthTag(), dados].map((p) => (typeof p === "string" ? p : p.toString("base64"))).join(":");
}

function decifrar(chave, guardado, contexto) {
  const partes = guardado.split(":");
  if (partes.length !== 4) throw new Error("formato de senha desconhecido");
  const [versao, iv, tag, dados] = partes;
  if (versao !== "v1" || !iv || !tag || !dados) throw new Error("formato de senha desconhecido");
  const ivBuf = Buffer.from(iv, "base64");
  const tagBuf = Buffer.from(tag, "base64");
  if (ivBuf.length !== 12 || tagBuf.length !== 16) throw new Error("formato de senha desconhecido");
  const d = createDecipheriv("aes-256-gcm", chave, ivBuf);
  d.setAAD(Buffer.from(contexto));
  d.setAuthTag(tagBuf);
  return Buffer.concat([d.update(Buffer.from(dados, "base64")), d.final()]).toString("utf8");
}

const texto = (v, max) => (typeof v === "string" && v.trim() ? v.trim().slice(0, max) : null);

/**
 * Handler HTTP com as rotas que o cliente h3suporte (RustDesk) chama no "servidor de API".
 * Contas, senhas e assinaturas ficam na Central; aqui ficam só o catálogo de endereços,
 * os dispositivos e a auditoria.
 */
export function criarApp({ config, banco, central, versao = async () => null, downloads = async () => null, ia = null, relogio = Date.now }) {
  const limiteLogin = criarLimite(10, 60_000);
  const limiteAuditoria = criarLimite(120, 60_000);
  const limiteSenhas = criarLimite(30, 60_000);
  const limiteIa = criarLimite(10, 60_000);
  const planosIa = config.planosIa ?? ["dev"];
  const validando = new Map();
  const equipes = new Map();
  const vistos = new Map();
  const acessos = new Map();
  const recusadasWeb = new Map();

  const ipDe = (req) => {
    if (config.confiarProxy) {
      const encaminhado = req.headers["x-forwarded-for"];
      if (typeof encaminhado === "string") {
        const primeiro = encaminhado.split(",")[0].trim();
        if (primeiro) return primeiro;
      }
    }
    return req.socket.remoteAddress ?? "";
  };

  const tokenDe = (req) => {
    const m = /^Bearer\s+(\S+)$/i.exec(req.headers.authorization ?? "");
    return m ? m[1] : null;
  };

  async function revalidar(token, tokenHash, sessao) {
    const agora = relogio();
    try {
      const r = await central.validar(token);
      if (r?.valida === true && r.conta && r.assinatura) {
        banco.salvarSessao(tokenHash, r, agora);
        return { conta: r.conta, assinatura: r.assinatura, uso: r.uso, validadaEm: agora };
      }
      if (r?.valida === false) {
        banco.apagarSessao(tokenHash);
        return null;
      }
    } catch {
      // Central fora, credencial do serviço recusada ou resposta inesperada: não derruba ninguém.
    }
    const pagoAte = Date.parse(sessao.assinatura?.pagoAte ?? "");
    if (agora >= pagoAte) return null;
    if (agora - sessao.validadaEm < config.toleranciaMs) return sessao;
    throw new ErroHttp(503, MENSAGENS.CENTRAL_FORA);
  }

  /**
   * Sessão `cw_…` da aba "Acesso remoto" do portal da Central: nasce na Central (não passa pelo /api/login daqui).
   * Na primeira vez a Central confirma e ela fica guardada como as outras; recusa fica em memória por 5 min.
   */
  async function adotarSessaoWeb(token, tokenHash) {
    if (!SESSAO_WEB.test(token)) return null;
    const agora = relogio();
    const recusadaAte = recusadasWeb.get(tokenHash);
    if (recusadaAte !== undefined) {
      if (recusadaAte > agora) return null;
      recusadasWeb.delete(tokenHash);
    }
    let r;
    try {
      r = await central.validar(token);
    } catch (e) {
      if (e instanceof ErroCentral && e.fora) throw new ErroHttp(503, MENSAGENS.CENTRAL_FORA);
      return null;
    }
    if (r?.valida !== true || !r.conta || !r.assinatura) {
      limparExpirados(recusadasWeb, MAX_RECUSADAS_WEB, (ate) => ate <= agora);
      recusadasWeb.set(tokenHash, agora + 5 * 60_000);
      return null;
    }
    banco.salvarSessao(tokenHash, r, agora);
    return { conta: r.conta, assinatura: r.assinatura, uso: r.uso, validadaEm: agora };
  }

  /** Sessão válida ou `ErroHttp` 401/503. Revalida na Central a cada `revalidarMs`. */
  async function autenticar(req, { segundoPlano = false } = {}) {
    const token = tokenDe(req);
    if (!token) throw new ErroHttp(401, "Faça login.");
    const tokenHash = hash(token);
    const sessao = banco.lerSessao(tokenHash) ?? (await adotarSessaoWeb(token, tokenHash));
    if (!sessao) throw new ErroHttp(401, "Sessão expirada. Faça login de novo.");
    let atual = sessao;
    if (relogio() - sessao.validadaEm >= config.revalidarMs) {
      let pendente = validando.get(tokenHash);
      if (!pendente) {
        pendente = revalidar(token, tokenHash, sessao).finally(() => validando.delete(tokenHash));
        validando.set(tokenHash, pendente);
      }
      // Rota no caminho da conexão: não espera a Central se a sessão ainda está paga
      // (ou dentro da tolerância offline quando pagoAte é null, como em assinaturas de provedor).
      const pagoAte = Date.parse(sessao.assinatura?.pagoAte ?? "");
      const aindaPago = Number.isNaN(pagoAte)
        ? relogio() - sessao.validadaEm < config.toleranciaMs
        : relogio() < pagoAte;
      if (segundoPlano && aindaPago) {
        pendente.catch(() => {});
      } else {
        atual = await pendente;
      }
    }
    if (!atual) throw new ErroHttp(401, "Sessão encerrada. Faça login de novo.");
    return { token, tokenHash, ...atual };
  }

  function vincular(corpo, sessao) {
    const id = texto(corpo.id, 64);
    const uuid = texto(corpo.uuid, 128);
    // Sem o uuid da máquina não há como saber se quem pede é o próprio computador: não vincula.
    if (!id || !uuid) return;
    banco.vincularDispositivo(
      {
        id,
        uuid,
        nome: texto(corpo.deviceInfo?.name, 120),
        so: texto(corpo.deviceInfo?.os, 120),
        contaId: sessao.conta.id,
        assinaturaId: sessao.assinatura.id,
      },
      relogio(),
    );
  }

  /**
   * Limite de computadores cheio no login: devolve, a quem já acertou a senha, as vagas ocupadas para o app oferecer
   * liberar uma (ou aumentar o plano).
   */
  function limiteDispositivos(res, d) {
    const limite = Number.isInteger(d?.limite) ? d.limite : null;
    const ocupados = (Array.isArray(d?.ocupados) ? d.ocupados : [])
      .filter((o) => typeof o?.id === "string" && UUID.test(o.id))
      .slice(0, 200)
      .map((o) => ({
        id: o.id,
        nome: texto(o.rotulo, 80),
        conta: texto(o.conta?.nome, 120),
        ultimo_acesso: texto(o.ultimoAcessoEm, 40),
        pode_liberar: o.podeLiberar === true,
      }));
    const mensagem =
      limite === null
        ? MENSAGENS.LIMITE_DISPOSITIVOS
        : `O plano permite ${limite} ${limite === 1 ? "computador" : "computadores"} e ${limite === 1 ? "ele já está" : "todos já estão"} em uso. ` +
          "Remova um computador da conta para entrar neste ou aumente o plano.";
    return enviar(res, 409, {
      error: mensagem,
      dispositivos: { limite, usados: Number.isInteger(d?.usados) ? d.usados : null, ocupados },
    });
  }

  async function login(req, res) {
    const corpo = await lerJson(req);
    if (config.loginDesligado) return erro(res, 503, "Login indisponível no momento. Avise o suporte da H3.");
    const ip = ipDe(req);
    if (!limiteLogin.consumir(ip, relogio())) return erro(res, 429, MENSAGENS.MUITAS_TENTATIVAS);
    const uuid = texto(corpo.uuid, 256);
    if (!uuid) return erro(res, 400, "Dispositivo sem identificação. Atualize o H3 Suporte.");
    const base = {
      dispositivoId: `h3s-${hash(uuid).slice(0, 48)}`,
      rotulo: texto(corpo.deviceInfo?.name, 80) ?? texto(corpo.id, 80) ?? undefined,
    };
    // Vaga escolhida pelo usuário para liberar quando o limite de computadores do plano está cheio.
    const liberar = texto(corpo.liberar_dispositivo, 64);
    if (liberar && UUID.test(liberar)) base.liberarDispositivo = liberar;
    const codigo = texto(corpo.tfaCode, 32) ?? texto(corpo.verificationCode, 32);
    const email = texto(corpo.username, 254)?.toLowerCase();
    const secret = texto(corpo.secret, 512);
    let pedido;
    if (secret && codigo) {
      pedido = { ...base, desafio: secret, codigoTotp: codigo };
    } else {
      if (!email || typeof corpo.password !== "string" || !corpo.password || corpo.password.length > 1024) {
        return erro(res, 400, "Informe e-mail e senha.");
      }
      pedido = { ...base, email, senha: corpo.password };
    }
    try {
      const r = await central.entrar(pedido, ip);
      if (!r?.sessao?.token || !r.conta || !r.assinatura) {
        return erro(res, 502, "Resposta inválida da central de licenças.");
      }
      banco.salvarSessao(hash(r.sessao.token), r, relogio());
      vincular(corpo, r);
      return enviar(res, 200, { type: "access_token", access_token: r.sessao.token, user: usuarioComPlano(r.conta, r.assinatura) });
    } catch (e) {
      if (e.codigo === "TOTP_NECESSARIO" && typeof e.corpo?.desafio === "string") {
        return enviar(res, 200, {
          type: "email_check",
          tfa_type: "tfa_check",
          secret: e.corpo.desafio,
          user: { name: email ?? texto(corpo.username, 254) ?? "" },
        });
      }
      if (!(e instanceof ErroCentral)) throw e;
      if (e.fora) return erro(res, 503, MENSAGENS.CENTRAL_FORA);
      if (e.codigo === "LIMITE_DISPOSITIVOS") return limiteDispositivos(res, e.corpo?.dispositivos);
      if (MENSAGENS[e.codigo]) return erro(res, e.status, MENSAGENS[e.codigo]);
      // Código desconhecido (credencial sva_ recusada, produto sem contas…): problema de configuração.
      console.error("central recusou o login", e.status, e.codigo, e.message);
      return erro(res, 503, "Login indisponível no momento. Avise o suporte da H3.");
    }
  }

  /**
   * Acessos remotos abertos da assinatura: id do acesso → { alvo, ate }. Fica em memória: se o serviço reinicia,
   * os apps repõem os seus na renovação seguinte.
   */
  function acessosDa(assinaturaId, agora) {
    let abertos = acessos.get(assinaturaId);
    if (!abertos) {
      limparExpirados(acessos, MAX_ACESSOS, (mapa) => {
        for (const [id, a] of mapa) if (a.ate <= agora) mapa.delete(id);
        return mapa.size === 0;
      });
      abertos = new Map();
      acessos.set(assinaturaId, abertos);
    }
    for (const [id, a] of abertos) if (a.ate <= agora) abertos.delete(id);
    return abertos;
  }

  /** Limite de acessos simultâneos do plano (`assinatura.limiteAcessos`); null = sem limite. */
  const limiteAcessos = (assinatura) =>
    Number.isInteger(assinatura?.limiteAcessos) && assinatura.limiteAcessos > 0 ? assinatura.limiteAcessos : null;

  async function abrirAcesso(req, res) {
    const corpo = await lerJson(req);
    const sessao = await autenticar(req, { segundoPlano: true });
    const id = texto(corpo.id, 64);
    const peer = texto(corpo.peer, 64);
    if (!id || !peer) return erro(res, 400, "Acesso sem identificação. Atualize o H3 Suporte.");
    const agora = relogio();
    const abertos = acessosDa(sessao.assinatura.id, agora);
    // Várias janelas da mesma conta no mesmo computador (controle, arquivos, terminal) contam como um acesso.
    const alvo = `${sessao.conta.id} ${peer}`;
    const limite = limiteAcessos(sessao.assinatura);
    const emUso = new Set([...abertos].filter(([outro]) => outro !== id).map(([, a]) => a.alvo));
    if (limite !== null && !abertos.has(id) && !emUso.has(alvo) && emUso.size >= limite) {
      return erro(
        res,
        409,
        `O plano permite ${limite} ${limite === 1 ? "acesso remoto" : "acessos remotos"} ao mesmo tempo. ` +
          "Encerre um acesso aberto ou fale com o responsável pela assinatura.",
      );
    }
    abertos.set(id, { alvo, ate: agora + ACESSO_VALIDADE_MS });
    return enviar(res, 200, { limite, em_uso: emUso.add(alvo).size });
  }

  /**
   * "Meus dispositivos": ID e senha de acesso dos computadores da conta, para abrir de qualquer app logado nela.
   * A senha só sai pela rota própria (um dispositivo por vez) e fica cifrada no banco.
   */
  async function dispositivosDaConta(req, res, rota) {
    const url = new URL(req.url ?? "/", "http://local");
    const corpo = req.method === "POST" ? await lerJson(req) : {};
    const sessao = await autenticar(req);
    if (!config.chaveDispositivos) {
      return erro(res, 503, "Os dispositivos da conta não estão ativados neste servidor. Avise o suporte da H3.");
    }
    const contaId = sessao.conta.id;
    const agora = relogio();
    if (rota === "GET /api/dispositivos-conta") {
      const lista = banco.dispositivosDaConta(contaId).map((d) => ({
        id: d.id,
        nome: d.nome ?? "",
        so: d.so ?? "",
        online: d.visto_em != null && agora - d.visto_em < ONLINE_MS,
        atualizado_em: d.atualizado_em,
      }));
      return enviar(res, 200, { total: lista.length, data: paginar(url, lista).data });
    }
    const id = texto(corpo.id, 64);
    if (!id) return erro(res, 400, "Dispositivo sem identificação.");
    const contexto = `${contaId}
${id}`;
    if (rota === "POST /api/dispositivos-conta") {
      const senha = typeof corpo.senha === "string" ? corpo.senha : "";
      if (!senha || senha.length > 128) return erro(res, 400, "Senha inválida.");
      if (!banco.temDispositivoConta(contaId, id) && banco.totalDispositivosConta(contaId) >= MAX_DISPOSITIVOS_CONTA) {
        return erro(res, 409, `Cada conta guarda até ${MAX_DISPOSITIVOS_CONTA} dispositivos. Remova algum para registrar outro.`);
      }
      banco.salvarDispositivoConta(
        { contaId, id, nome: texto(corpo.nome, 120), so: texto(corpo.so, 120), senha: cifrar(config.chaveDispositivos, senha, contexto) },
        agora,
      );
      return enviar(res, 200, {});
    }
    if (rota === "POST /api/dispositivos-conta/senha") {
      if (!limiteSenhas.consumir(contaId, agora)) return erro(res, 429, MENSAGENS.MUITAS_TENTATIVAS);
      const guardado = banco.senhaDoDispositivoConta(contaId, id);
      if (!guardado) return erro(res, 404, "Dispositivo não registrado nesta conta.");
      let senha;
      try {
        senha = decifrar(config.chaveDispositivos, guardado, contexto);
      } catch {
        return erro(res, 500, "Não foi possível ler a senha guardada. Registre o dispositivo de novo.");
      }
      banco.registrarAuditoria({ tipo: "senha_dispositivo", dispositivo: id, dados: JSON.stringify({ conta: contaId }) }, agora);
      return enviar(res, 200, { senha });
    }
    // POST /api/dispositivos-conta/remover
    return banco.removerDispositivoConta(contaId, id) ? enviar(res, 200, {}) : erro(res, 404, "Dispositivo não registrado nesta conta.");
  }

  async function equipe(sessao) {
    const id = sessao.assinatura.id;
    const agora = relogio();
    const cache = equipes.get(id);
    if (cache && cache.ate > agora) return cache.contas;
    try {
      const r = await central.equipe(sessao.token);
      const contas = Array.isArray(r?.contas) ? r.contas : [sessao.conta];
      const atualizadoEm = relogio();
      equipes.delete(id);
      limparExpirados(equipes, MAX_EQUIPES, (v) => v.ate <= atualizadoEm);
      equipes.set(id, { contas, ate: atualizadoEm + EQUIPE_CACHE_MS });
      return contas;
    } catch {
      return cache?.contas ?? [sessao.conta];
    }
  }

  /**
   * Instaladores com IA: só para cliente em modo DEV na Central ou assinatura de um dos planos de `planosIa`. Os demais
   * recebem o mesmo 404 de uma rota que não existe, sem revelar que o arquivo existe.
   */
  async function instaladoresIa(req, res, rota, url) {
    const sessao = await autenticar(req);
    const plano = String(sessao.assinatura?.plano?.nome ?? "").trim().toLowerCase();
    // O modo DEV da Central é um marcador do cliente (`assinatura.dev`), não o nome do plano.
    if (!ia || !(sessao.assinatura?.dev === true || planosIa.includes(plano))) return erro(res, 404, "Não encontrado.");
    let lista;
    try {
      lista = await ia.listar();
    } catch {
      return erro(res, 502, "Não foi possível consultar os instaladores agora.");
    }
    if (rota === "GET /api/downloads-ia") {
      if (!lista?.length) return erro(res, 404, "Nenhum instalador com IA disponível.");
      return enviar(res, 200, {
        arquivos: lista.flatMap((i) =>
          i.arquivos.map((a) => ({
            nome: a.nome,
            plataforma: i.plataforma,
            arquitetura: i.arquitetura,
            tipo: a.tipo,
            versao: i.versao,
            tamanho: a.tamanho,
            criadoEm: i.criadoEm,
            url: `/api/downloads-ia/${i.artefato}/${encodeURIComponent(a.nome)}`,
          })),
        ),
      });
    }
    let artefato, nome;
    try {
      [artefato, nome] = url.pathname.slice("/api/downloads-ia/".length).split("/").map((p) => decodeURIComponent(p));
    } catch {
      return erro(res, 404, "Não encontrado.");
    }
    if (!artefato || !nome || artefato === "." || artefato === ".." || nome === "." || nome === ".." || /[/\\\0]/.test(artefato) || /[/\\\0]/.test(nome)) {
      return erro(res, 404, "Não encontrado.");
    }
    const arquivo = await ia.arquivo(artefato, nome);
    if (!arquivo) return erro(res, 404, "Não encontrado.");
    if (!limiteIa.consumir(sessao.conta.id, relogio())) return erro(res, 429, MENSAGENS.MUITAS_TENTATIVAS);
    banco.registrarAuditoria(
      { tipo: "download_ia", dados: JSON.stringify({ conta: sessao.conta.id, arquivo: arquivo.nome, versao: arquivo.versao }) },
      relogio(),
    );
    const nomeSeguro = String(arquivo.nome).replace(/["\r\n\\]/g, "_");
    res.writeHead(200, {
      "content-type": "application/octet-stream",
      "content-length": arquivo.tamanho,
      "content-disposition": `attachment; filename="${nomeSeguro}"`,
      ...CABECALHOS_SEGURANCA,
    });
    await pipeline(ia.abrir(arquivo.caminho), res);
  }

  async function rotear(req, res) {
    let url;
    try {
      url = new URL(req.url ?? "/", "http://local");
    } catch {
      throw new ErroHttp(400, "URL inválida.");
    }
    const rota = `${req.method} ${url.pathname.replace(/\/+$/, "")}`;
    const agora = relogio();

    if (rota === "GET /api/downloads-ia" || (req.method === "GET" && /^\/api\/downloads-ia\/[^/]+\/[^/]+$/.test(url.pathname))) {
      return instaladoresIa(req, res, rota, url);
    }

    switch (rota) {
      case "GET /saude":
        return enviar(res, 200, { ok: true });
      case "GET /api/login-options":
        return enviar(res, 200, []);
      // Atualizador do app: responde {url} com a página do último release assinado.
      case "GET /api/versao":
      case "POST /api/versao": {
        if (req.method === "POST") await lerCorpo(req, LIMITE_CORPO);
        const url = await versao();
        return url ? enviar(res, 200, { url }) : erro(res, 404, "Nenhuma versão publicada.");
      }
      case "GET /api/downloads": {
        const dados = await downloads();
        return dados ? enviar(res, 200, dados) : erro(res, 404, "Nenhuma versão publicada.");
      }
      case "POST /api/login":
        return login(req, res);
      case "POST /api/currentUser": {
        const corpo = await lerJson(req);
        const sessao = await autenticar(req);
        vincular(corpo, sessao);
        return enviar(res, 200, usuarioComPlano(sessao.conta, sessao.assinatura));
      }
      case "POST /api/logout": {
        const corpo = await lerJson(req);
        const token = tokenDe(req);
        if (token) {
          const tokenHash = hash(token);
          const sessao = banco.lerSessao(tokenHash);
          const id = texto(corpo.id, 64);
          if (sessao && id) banco.desvincularDispositivo(id, sessao.conta.id);
          banco.apagarSessao(tokenHash);
          central.sair(token).catch(() => {});
        }
        return enviar(res, 200, {});
      }
      case "POST /api/acessos/abrir":
        return abrirAcesso(req, res);
      case "POST /api/acessos/fechar": {
        const corpo = await lerJson(req);
        const sessao = await autenticar(req);
        const id = texto(corpo.id, 64);
        if (id) {
          const abertos = acessos.get(sessao.assinatura.id);
          if (abertos) {
            abertos.delete(id);
            if (abertos.size === 0) acessos.delete(sessao.assinatura.id);
          }
        }
        return enviar(res, 200, {});
      }
      case "POST /api/heartbeat": {
        const corpo = await lerJson(req);
        const id = texto(corpo.id, 64);
        if (id && (vistos.get(id) ?? 0) + VISTO_INTERVALO_MS <= agora) {
          vistos.delete(id);
          limparExpirados(vistos, MAX_VISTOS, (vistoEm) => vistoEm + VISTO_INTERVALO_MS <= agora);
          vistos.set(id, agora);
          banco.marcarVisto(id, agora);
        }
        return enviar(res, 200, {});
      }
      case "POST /api/sysinfo_ver":
        await lerCorpo(req, LIMITE_CORPO);
        return enviar(res, 200, "1");
      case "POST /api/sysinfo": {
        const corpo = await lerJson(req);
        const id = texto(corpo.id, 64);
        if (!id) return enviar(res, 200, "ID_NOT_FOUND");
        banco.registrarSysinfo(
          {
            id,
            uuid: texto(corpo.uuid, 128),
            nome: texto(corpo.hostname, 120),
            so: texto(corpo.os, 120),
            versao: texto(corpo.version, 32),
          },
          agora,
        );
        return enviar(res, 200, "SYSINFO_UPDATED");
      }
      case "GET /api/ab": {
        const sessao = await autenticar(req);
        const dados = banco.lerCatalogo(sessao.conta.id);
        return dados ? enviar(res, 200, { data: dados, licensed_devices: 0 }) : enviar(res, 200, "null");
      }
      case "POST /api/ab": {
        const sessao = await autenticar(req);
        const corpo = await lerJson(req, LIMITE_CATALOGO);
        if (typeof corpo.data !== "string") return erro(res, 400, "Catálogo inválido.");
        try {
          JSON.parse(corpo.data);
        } catch {
          return erro(res, 400, "Catálogo inválido.");
        }
        banco.salvarCatalogo(sessao.conta.id, corpo.data, agora);
        return enviar(res, 200, "");
      }
      case "GET /api/users": {
        const sessao = await autenticar(req);
        const contas = (await equipe(sessao)).filter((c) => c.ativo !== false).map(usuario);
        return enviar(res, 200, paginar(url, contas));
      }
      case "GET /api/peers": {
        const sessao = await autenticar(req);
        const nomes = new Map((await equipe(sessao)).map((c) => [c.id, c.email]));
        const lista = banco
          .dispositivosDaAssinatura(sessao.assinatura.id)
          .filter((d) => nomes.has(d.conta_id))
          .map((d) => ({
            id: d.id,
            info: { device_name: d.nome ?? "", os: d.so ?? "", username: "" },
            status: d.visto_em != null && agora - d.visto_em < ONLINE_MS ? 1 : 0,
            user: nomes.get(d.conta_id),
            user_name: nomes.get(d.conta_id),
            note: "",
          }));
        return enviar(res, 200, paginar(url, lista));
      }
      case "GET /api/conta/uso": {
        const sessao = await autenticar(req);
        const alvos = new Set([...acessosDa(sessao.assinatura.id, agora).values()].map((a) => a.alvo));
        return enviar(res, 200, {
          assinatura: resumoAssinatura(sessao.assinatura),
          acessos_em_uso: alvos.size,
          // Vagas ocupadas na Central (as que o limite do plano conta); sem esse dado, os computadores vistos aqui.
          dispositivos: Number.isInteger(sessao.uso?.dispositivos)
            ? sessao.uso.dispositivos
            : banco.dispositivosDaAssinatura(sessao.assinatura.id).length,
          contas: (await equipe(sessao)).filter((c) => c.ativo !== false).length,
        });
      }
      case "GET /api/dispositivos-conta":
      case "POST /api/dispositivos-conta":
      case "POST /api/dispositivos-conta/senha":
      case "POST /api/dispositivos-conta/remover":
        return dispositivosDaConta(req, res, rota);
      case "GET /api/device-group/accessible":
        await autenticar(req);
        return enviar(res, 200, { total: 0, data: [] });
      case "POST /api/audit/conn":
      case "POST /api/audit/file":
      case "POST /api/audit/alarm": {
        if (!limiteAuditoria.consumir(ipDe(req), agora)) return erro(res, 429, MENSAGENS.MUITAS_TENTATIVAS);
        const corpo = await lerJson(req);
        banco.registrarAuditoria(
          {
            tipo: rota.slice("POST /api/audit/".length),
            dispositivo: texto(corpo.id, 64),
            nonce: texto(corpo.nonce, 64),
            dados: JSON.stringify(corpo),
          },
          agora,
        );
        return enviar(res, 200, "");
      }
      case "PUT /api/audit": {
        const sessao = await autenticar(req);
        const corpo = await lerJson(req);
        const guid = texto(corpo.guid, 128);
        const nota = texto(corpo.note, 2000);
        if (!guid) return erro(res, 400, "Identificador da sessão ausente.");
        banco.registrarAuditoria(
          {
            tipo: "note",
            dispositivo: texto(corpo.id, 64),
            nonce: `note:${guid}`,
            dados: JSON.stringify({ guid, note: nota ?? "", contaId: sessao.conta.id }),
          },
          agora,
        );
        return enviar(res, 200, "");
      }
      default:
        return erro(res, 404, "Não encontrado.");
    }
  }

  return async function handler(req, res) {
    try {
      await rotear(req, res);
    } catch (e) {
      if (res.headersSent) return;
      if (e instanceof ErroHttp) return erro(res, e.status, e.message);
      console.error("erro na requisição", req.method, req.url?.split("?")[0], e);
      erro(res, 500, "Erro interno.");
    }
  };
}
