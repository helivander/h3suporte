import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/shared_state.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/h3_estilo.dart';
import '../../common/widgets/toolbar.dart';
import '../../consts.dart';
import '../../models/h3_comandos_rapidos.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import 'h3_acoes_sessao.dart';

/// Anunciado pelo agente que sabe travar teclado e mouse separadamente.
const kH3TravaSeparada = 'h3_input_lock';

/// Permite que menus da barra abram seu conteúdo como subpágina dentro do painel.
class H3PainelSubpagina extends InheritedWidget {
  final void Function(String titulo, List<Widget> Function(BuildContext) itens)
      _abrir;
  final VoidCallback _atualizar;

  const H3PainelSubpagina({
    Key? key,
    required void Function(
            String titulo, List<Widget> Function(BuildContext) itens)
        abrir,
    required VoidCallback atualizar,
    required Widget child,
  })  : _abrir = abrir,
        _atualizar = atualizar,
        super(key: key, child: child);

  static H3PainelSubpagina? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<H3PainelSubpagina>();

  static void abrir(BuildContext context, String titulo,
          List<Widget> Function(BuildContext) itens) =>
      maybeOf(context)?._abrir(titulo, itens);

  static void atualizar(BuildContext context) =>
      maybeOf(context)?._atualizar();

  @override
  bool updateShouldNotify(H3PainelSubpagina old) => false;
}

/// Menu lateral com as ações da sessão. Reaproveita `toolbarControls` para
/// que as regras de permissão sejam as mesmas do menu da barra.
class H3PainelSessao extends StatefulWidget {
  final String id;
  final FFI ffi;

  /// Comandos rápidos e ações extras fornecidos pela barra.
  final List<Widget> Function() acoes;

  /// Menus da sessão (exibição, teclado, chat…) fornecidos pela barra.
  final List<Widget> Function() ajustes;
  const H3PainelSessao(
      {Key? key,
      required this.id,
      required this.ffi,
      required this.acoes,
      required this.ajustes})
      : super(key: key);

  @override
  State<H3PainelSessao> createState() => _H3PainelSessaoState();
}

class _H3PainelSessaoState extends State<H3PainelSessao> {
  String? _subtitulo;
  List<Widget> Function(BuildContext)? _construirSub;
  final TextEditingController _buscaCtrl = TextEditingController();
  String _busca = '';
  bool _copiado = false;

  String get id => widget.id;
  FFI get ffi => widget.ffi;

  @override
  void dispose() {
    _buscaCtrl.dispose();
    super.dispose();
  }

  void _abrirSub(String titulo, List<Widget> Function(BuildContext) itens) {
    setState(() {
      _subtitulo = titulo;
      _construirSub = itens;
    });
  }

  void _fecharSub() {
    setState(() {
      _subtitulo = null;
      _construirSub = null;
    });
  }

  void _atualizarSub() {
    if (_subtitulo != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() => ffi.h3PainelAberto.value
        ? Consumer<FfiModel>(
            builder: (context, _, __) => Obx(() {
                  // Reconstrói quando o modo privacidade muda.
                  PrivacyModeState.find(id).value;
                  return H3PainelSubpagina(
                    abrir: _abrirSub,
                    atualizar: _atualizarSub,
                    child: _painel(context),
                  );
                }))
        : const SizedBox.shrink());
  }

  Widget _painel(BuildContext context) {
    final t = H3Tokens.of(context);
    final m = ffi.ffiModel;
    final pi = m.pi;
    final podeControlar = m.keyboard && !m.viewOnly;
    final controles = {
      for (final c in toolbarControls(context, id, ffi))
        if (c.actionId != null && c.onPressed != null)
          c.actionId!: c.onPressed!
    };
    final itensControle = <({String busca, Widget widget})>[];
    void acao(IconData icone, String titulo, String detalhe, VoidCallback? fn,
        {bool ativo = false}) {
      if (fn != null) {
        itensControle.add((
          busca: _normalizar('$titulo $detalhe'),
          widget: _item(t, icone, titulo, detalhe, fn, ativo: ativo),
        ));
      }
    }

    void rodar(H3Comando c) =>
        executarComandoRapido(ffi.sessionId, c, pi.platform);

    acao(Icons.keyboard, 'Ctrl+Alt+Del', 'Envia combinação de segurança',
        controles[kShortcutActionSendCtrlAltDel]);
    acao(Icons.lock, 'Bloquear sessão', 'Bloqueia a tela do usuário remoto',
        controles[kShortcutActionInsertLock]);
    acao(Icons.restart_alt, 'Reiniciar PC', 'Reinicia o computador remoto',
        controles[kShortcutActionRestartRemote]);
    acao(Icons.refresh, 'Atualizar tela', 'Recarrega a imagem da sessão',
        controles[kShortcutActionRefresh]);
    acao(Icons.photo_camera, 'Capturar tela', 'Salva uma captura da tela',
        controles[kShortcutActionScreenshot]);
    if (bind.mainGetLocalOption(key: kOptionHideRecordingButton) != 'Y' &&
        (m.permissions['recording'] != false || ffi.recordingModel.start)) {
      itensControle.add((
        busca: 'gravar sessao video gravacao',
        widget: ChangeNotifierProvider.value(
          value: ffi.recordingModel,
          child: Consumer<RecordingModel>(
              builder: (_, r, __) => _chave(
                  t,
                  Icons.videocam,
                  'Gravar sessão',
                  r.start
                      ? 'Gravação em andamento'
                      : 'Registra o atendimento em vídeo',
                  r.start,
                  (_) => r.toggle())),
        ),
      ));
    }
    final telaCheia = stateGlobal.fullscreen.isTrue;
    itensControle.add((
      busca: 'tela cheia fullscreen expandir janela',
      widget: _chave(
          t,
          telaCheia ? Icons.fullscreen_exit : Icons.fullscreen,
          'Tela cheia',
          'Expande a janela da sessão',
          telaCheia,
          (v) => stateGlobal.setFullscreen(v)),
    ));
    if (telaCheia && !isMacOS && !isWebDesktop) {
      acao(
          Icons.minimize,
          'Minimizar janela',
          'Recolhe a janela da sessão',
          () => WindowController.fromWindowId(stateGlobal.windowId).minimize());
    }
    // Ações atendidas pelo agente só aparecem se a máquina já souber atendê-las.
    final agente = podeControlar && pi.platformAdditions[kH3Acoes] == true;
    final windows = pi.platform == kPeerPlatformWindows;
    if (agente && pi.platform != kPeerPlatformMacOS) {
      itensControle.add((
        busca: 'ocultar plano de fundo papel parede wallpaper',
        widget: Obx(() {
          final oculto = ffi.h3FundoOculto.value;
          return _chave(
              t,
              Icons.wallpaper,
              'Ocultar plano de fundo',
              'Deixa o fundo neutro durante o suporte',
              oculto, (v) {
            pedirAcaoH3(ffi, v ? 'ocultar-fundo' : 'mostrar-fundo');
            ffi.h3FundoOculto.value = v;
          });
        }),
      ));
    }
    acao(Icons.notifications, 'Notificar usuário',
        'Envia um aviso no chat da máquina', () => notificarH3(ffi));
    if (podeControlar &&
        (pi.platform == kPeerPlatformWindows ||
            pi.platform == kPeerPlatformMacOS)) {
      acao(Icons.public, 'Abrir site', 'Abre um endereço http(s) na máquina',
          () => _abrirSite(rodar));
    }
    if (podeControlar) {
      acao(Icons.integration_instructions, 'Executar script',
          'Digita comandos no terminal remoto', () => scriptH3(ffi));
      final playbooks = playbooksPara(pi.platform);
      if (playbooks.isNotEmpty) {
        acao(
            Icons.playlist_play_rounded,
            'Playbooks rápidos',
            'Automações guiadas de diagnóstico e reparo',
            () => _abrirSub('Playbooks rápidos',
                (ctx) => _construirPlaybooks(ctx, pi.platform, playbooks)));
      }
      acao(
          Icons.health_and_safety_outlined,
          'Diagnóstico rápido',
          'Exibe CPU, RAM, disco e rede em 1 clique',
          () => _diagnosticoRapido(pi.platform));
    }
    if (podeControlar && pi.platform == kPeerPlatformWindows) {
      acao(
          Icons.monitor_heart,
          'Gerenciador de Tarefas',
          'Abre o Gerenciador de Tarefas',
          () => rodar(const H3Comando.executar('Tarefas', 'taskmgr')));
      acao(
          Icons.terminal,
          'PowerShell',
          'Abre o terminal PowerShell',
          () => rodar(const H3Comando.executar('PowerShell', 'powershell')));
    }
    if (podeControlar && m.permissions['clipboard'] != false) {
      acao(
          Icons.content_paste,
          'Enviar cópia',
          'Envia sua área de transferência',
          () => bind.sessionToggleOption(
              sessionId: ffi.sessionId, value: 'h3-enviar-copia'));
      if (agente) {
        acao(Icons.download, 'Trazer cópia',
            'Copia o texto selecionado na máquina',
            () => pedirAcaoH3(ffi, 'trazer-copia'));
      }
    }
    acao(Icons.content_paste_go, 'Digitar cópia',
        'Digita o texto copiado como teclas',
        controles[kShortcutActionSendClipboardKeystrokes]);
    if (agente) {
      acao(Icons.group_add, 'Convidar técnico',
          'Gera convite para outra pessoa acessar',
          () => pedirAcaoH3(ffi, 'convite'));
    }
    if (m.isPeerAndroid) {
      acao(
          Icons.phone_android,
          'Ações do celular',
          'Botões de navegação e volume',
          () => ffi.dialogManager.setMobileActionsOverlayVisible(
              !ffi.dialogManager.mobileActionsOverlayVisible.value));
    }
    if (kH3IaBuild && !isWeb) {
      acao(Icons.smart_toy_outlined, 'Assistente IA',
          'Abre o painel do assistente', ffi.aiAgentModel.togglePanel);
    }

    final privacidade =
        toolbarPrivacyMode(PrivacyModeState.find(id), context, id, ffi);
    final travas = _travas(t);
    final acoesExtras = widget.acoes();
    final ajustesLista = widget.ajustes();

    final itensArquivos = <({String busca, Widget widget})>[
      if (podeControlar && m.permissions['file'] != false)
        (
          busca: 'enviar arquivo area de trabalho upload',
          widget: _item(
              t,
              Icons.upload_file,
              'Enviar arquivo',
              'Vai para a Área de Trabalho · ou arraste e solte na tela',
              () => escolherEEnviarH3(context, id, ffi)),
        ),
      (
        busca: 'arquivos da maquina transferencia baixar enviar pasta',
        widget: _item(
            t,
            Icons.folder_open,
            'Arquivos da máquina',
            'Enviar, baixar e organizar arquivos da máquina',
            () => connect(context, id,
                isFileTransfer: true,
                connToken:
                    bind.sessionGetConnToken(sessionId: ffi.sessionId))),
      ),
    ];

    final itensConexao = <({String busca, Widget widget})>[
      (
        busca: 'reiniciar conexao reconectar tela',
        widget: _item(
            t,
            Icons.sync,
            'Reiniciar conexão',
            'Reconecta a sessão de tela',
            () => ffi.ffiModel
                .reconnect(ffi.dialogManager, ffi.sessionId, false)),
      ),
      if (agente && windows && m.permissions['restart'] != false) ...[
        (
          busca: 'reiniciar agente servico tela',
          widget: _item(
              t,
              Icons.restart_alt,
              'Reiniciar agente',
              'Reinicia o serviço do agente de tela',
              () => confirmarAcaoH3(
                  ffi,
                  'reiniciar-servico',
                  'Reiniciar agente',
                  'A sessão vai cair por alguns segundos. Continuar?')),
        ),
        (
          busca: 'recuperar conexao reinstalar agente',
          widget: _item(
              t,
              Icons.medical_services,
              'Recuperar conexão',
              'Reinstala o agente de tela — use se nada mais resolver',
              () => confirmarAcaoH3(
                  ffi,
                  'recuperar',
                  'Recuperar conexão',
                  'O agente será baixado e reinstalado. A máquina pode ficar '
                      'alguns minutos sem acesso. Continuar?'),
              cor: t.perigo),
        ),
      ],
      (
        busca: 'encerrar sessao desconectar fechar sair',
        widget: _item(t, Icons.close_rounded, 'Encerrar sessão',
            'Desconecta desta máquina', () async {
          if (await showConnEndAuditDialogCloseCanceled(ffi: ffi)) {
            return;
          }
          closeConnection(id: id);
        }, cor: t.perigo),
      ),
    ];

    final termo = _normalizar(_busca.trim());
    final playbooks =
        podeControlar ? playbooksPara(pi.platform) : const <H3Playbook>[];
    final resultadosBusca = termo.isEmpty
        ? const <Widget>[]
        : <Widget>[
            for (final i in itensControle)
              if (i.busca.contains(termo)) i.widget,
            for (final p in playbooks)
              if (_normalizar('${p.titulo} ${p.descricao}').contains(termo))
                _itemPlaybook(t, pi.platform, p),
            if ('comandos rapidos atalhos terminais cmd regedit servicos diagnostico'
                .contains(termo))
              ...acoesExtras,
            if ('modo privacidade ocultar tela'.contains(termo))
              for (final p in privacidade)
                _chaveWidget(
                    t, Icons.visibility_off, p.child, p.value, p.onChanged),
            if ('travar teclado mouse bloquear usuario'.contains(termo))
              ...travas,
            if ('selecionar tela monitor exibicao resolucao escala qualidade codec teclado cursor chat chamada voz'
                .contains(termo))
              ...ajustesLista,
            for (final i in itensArquivos)
              if (i.busca.contains(termo)) i.widget,
            for (final i in itensConexao)
              if (i.busca.contains(termo)) i.widget,
          ];

    return Material(
      color: t.painel,
      elevation: 12,
      shape: Border(right: BorderSide(color: t.linha)),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Row(children: [
            if (_subtitulo != null)
              IconButton(
                tooltip: translate('Back'),
                icon: Icon(Icons.arrow_back, color: t.texto, size: 20),
                onPressed: _fecharSub,
              )
            else
              const SizedBox(width: 8),
            Expanded(
              child: Text(_subtitulo ?? pi.hostname,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: t.texto, fontWeight: FontWeight.w700)),
            ),
            IconButton(
              tooltip: translate('Close'),
              icon: Icon(Icons.close, color: t.apagado, size: 20),
              onPressed: () {
                _fecharSub();
                ffi.h3PainelAberto.value = false;
              },
            ),
          ]),
        ),
        Divider(height: 1, color: t.linha),
        if (_subtitulo == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
            child: TextField(
              controller: _buscaCtrl,
              onChanged: (v) => setState(() => _busca = v),
              style: TextStyle(color: t.texto, fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Buscar função...',
                hintStyle: TextStyle(color: t.apagado, fontSize: 13),
                prefixIcon: Icon(Icons.search, color: t.apagado, size: 18),
                suffixIcon: _busca.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close, color: t.apagado, size: 16),
                        onPressed: () {
                          _buscaCtrl.clear();
                          setState(() => _busca = '');
                        },
                      )
                    : null,
                isDense: true,
                filled: true,
                fillColor: t.painel2,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: t.linha),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: t.linha),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: t.destaque),
                ),
              ),
            ),
          ),
        Expanded(
          child: IndexedStack(
            index: _subtitulo != null && _construirSub != null ? 1 : 0,
            children: [
              if (termo.isNotEmpty)
                ListView(
                  padding: const EdgeInsets.all(14),
                  children: resultadosBusca.isEmpty
                      ? [
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              'Nenhuma função encontrada para "$_busca".',
                              textAlign: TextAlign.center,
                              style:
                                  TextStyle(color: t.apagado, fontSize: 12),
                            ),
                          ),
                        ]
                      : resultadosBusca,
                )
              else
                ListView(padding: const EdgeInsets.all(14), children: [
                  _resumoSessao(t, m),
                  _titulo(t, 'Controle remoto'),
                  for (final i in itensControle) i.widget,
                  ...acoesExtras,
                  if (privacidade.isNotEmpty || travas.isNotEmpty) ...[
                    _titulo(t, 'Sessão'),
                    for (final p in privacidade)
                      _chaveWidget(
                          t, Icons.visibility_off, p.child, p.value, p.onChanged),
                    ...travas,
                  ],
                  _titulo(t, 'Ajustes'),
                  ...ajustesLista,
                  _titulo(t, 'Arquivos'),
                  for (final i in itensArquivos) i.widget,
                  _titulo(t, 'Conexão'),
                  for (final i in itensConexao) i.widget,
                ]),
              if (_subtitulo != null && _construirSub != null)
                ListView(
                  padding: const EdgeInsets.all(14),
                  children: _construirSub!(context),
                )
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
      ]),
    );
  }

  List<Widget> _travas(H3Tokens t) {
    final m = ffi.ffiModel;
    if (m.pi.platform != kPeerPlatformWindows ||
        !m.keyboard ||
        m.viewOnly ||
        m.permissions['block_input'] == false) {
      return const [];
    }
    Widget chave(IconData icone, String titulo, String detalhe, RxBool estado,
            String ligar, String desligar) =>
        Obx(() => _chave(t, icone, titulo, detalhe, estado.value, (v) {
              bind.sessionToggleOption(
                  sessionId: ffi.sessionId, value: v ? ligar : desligar);
              estado.value = v;
            }));

    final separado = m.pi.platformAdditions[kH3TravaSeparada] == true;
    return [
      if (separado) ...[
        chave(
            Icons.keyboard,
            'Travar teclado do usuário',
            'Você continua digitando normalmente',
            ffi.h3TravaTeclado,
            'block-keyboard',
            'unblock-keyboard'),
        chave(
            Icons.mouse,
            'Travar mouse do usuário',
            'Inclui touchpad; você continua controlando',
            ffi.h3TravaMouse,
            'block-mouse',
            'unblock-mouse'),
      ] else
        chave(
            Icons.block,
            'Travar teclado e mouse',
            'Atualize o agente da máquina para travar separadamente',
            BlockInputState.find(id),
            'block-input',
            'unblock-input'),
    ];
  }

  void _diagnosticoRapido(String plataforma) {
    final comando = plataforma == kPeerPlatformWindows
        ? r'powershell -NoExit -Command "Write-Host \"=== H3 DIAGNOSTICO ===\" -ForegroundColor Cyan; '
            r'Get-CimInstance Win32_OperatingSystem | Select-Object CSName,Caption,@{N=\"RAM_Livre_GB\";E={[math]::Round($_.FreePhysicalMemory/1MB,2)}},@{N=\"RAM_Total_GB\";E={[math]::Round($_.TotalVisibleMemorySize/1MB,2)}} | Format-List; '
            r'Get-PSDrive -PSProvider FileSystem | Select-Object Name,@{N=\"Livre_GB\";E={[math]::Round($_.Free/1GB,2)}},@{N=\"Usado_GB\";E={[math]::Round($_.Used/1GB,2)}} | Format-Table -AutoSize; '
            r'Get-NetIPAddress -AddressFamily IPv4 | Where-Object {$_.IPAddress -ne \"127.0.0.1\"} | Select-Object InterfaceAlias,IPAddress | Format-Table -AutoSize"'
        : 'uname -a; uptime; df -h /; ifconfig || ip -brief a';
    if (plataforma == kPeerPlatformWindows) {
      executarComandoRapido(ffi.sessionId,
          H3Comando.executar('Diagnóstico rápido', comando), plataforma);
    } else {
      executarScript(ffi.sessionId, comando, plataforma);
    }
  }

  void _abrirSite(void Function(H3Comando) rodar) {
    final url = TextEditingController(text: 'https://');
    String? erro;
    ffi.dialogManager.show((setState, close, context) {
      submit() {
        final uri = Uri.tryParse(url.text.trim());
        if (uri == null ||
            !(uri.isScheme('http') || uri.isScheme('https')) ||
            uri.host.isEmpty) {
          setState(() => erro = 'Informe um endereço http(s) válido');
          return;
        }
        close();
        // `uri.toString()` codifica espaços e quebras de linha antes de
        // o texto ser digitado na máquina remota.
        rodar(H3Comando.executar('Abrir site', uri.toString()));
      }

      return CustomAlertDialog(
        title: const Text('Abrir site na máquina'),
        content: TextField(
          controller: url,
          autofocus: true,
          decoration: InputDecoration(errorText: erro),
        ),
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('OK', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: close,
      );
    });
  }

  Widget _resumoSessao(H3Tokens t, FfiModel m) {
    final pi = m.pi;
    final iconeSo = pi.platform == kPeerPlatformMacOS
        ? Icons.laptop_mac
        : pi.platform == kPeerPlatformLinux
            ? Icons.terminal
            : pi.platform == kPeerPlatformAndroid
                ? Icons.phone_android
                : Icons.computer;
    final sub = [
      if (pi.username.isNotEmpty) pi.username,
      if (id.isNotEmpty) id,
    ].join(' · ');

    Widget selo(String texto, Color cor) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: cor.withOpacity(0.14),
            borderRadius: BorderRadius.circular(H3Raios.full),
            border: Border.all(color: cor.withOpacity(0.35)),
          ),
          child: Text(texto,
              style: TextStyle(
                  color: cor, fontSize: 10.5, fontWeight: FontWeight.w600)),
        );

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: t.painel2,
        borderRadius: BorderRadius.circular(H3Raios.md),
        border: Border.all(color: t.linha),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            _icone(t, iconeSo),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pi.hostname.isNotEmpty ? pi.hostname : id,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: t.texto,
                        fontSize: 13,
                        fontWeight: FontWeight.w700),
                  ),
                  if (sub.isNotEmpty)
                    Text(sub,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: t.apagado, fontSize: 11)),
                ],
              ),
            ),
            IconButton(
              tooltip: _copiado ? 'Copiado!' : 'Copiar dados da máquina',
              visualDensity: VisualDensity.compact,
              icon: Icon(_copiado ? Icons.check : Icons.copy_rounded,
                  size: 16, color: _copiado ? t.ok : t.apagado),
              onPressed: () {
                final info = [
                  'ID: $id',
                  if (pi.hostname.isNotEmpty) 'Host: ${pi.hostname}',
                  if (pi.username.isNotEmpty) 'Usuário: ${pi.username}',
                  if (pi.platform.isNotEmpty) 'SO: ${pi.platform}',
                ].join(' | ');
                Clipboard.setData(ClipboardData(text: info));
                setState(() => _copiado = true);
                Future.delayed(const Duration(seconds: 2), () {
                  if (mounted) setState(() => _copiado = false);
                });
              },
            ),
          ]),
          const SizedBox(height: 10),
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: ffi.qualityMonitorModel),
              ChangeNotifierProvider.value(value: ffi.recordingModel),
            ],
            child: Consumer2<QualityMonitorModel, RecordingModel>(
              builder: (_, qm, rec, __) => Obx(() {
                final d = qm.data;
                final direto = m.direct;
                final privativo = PrivacyModeState.find(id).value;
                final travaTudo = BlockInputState.find(id).value;
                final travaTeclado = ffi.h3TravaTeclado.value;
                final travaMouse = ffi.h3TravaMouse.value;
                final fundoOculto = ffi.h3FundoOculto.value;
                final selos = <Widget>[
                  if (direto != null)
                    selo(direto ? 'Direta (P2P)' : 'Relay',
                        direto ? t.ok : t.aviso),
                  if (d.delay != null && d.delay!.isNotEmpty)
                    selo(d.delay!, t.info),
                  if (d.fps != null && d.fps!.isNotEmpty)
                    selo('${d.fps} fps', t.apagado),
                  if (d.codecFormat != null && d.codecFormat!.isNotEmpty)
                    selo(d.codecFormat!, t.apagado),
                  if (m.viewOnly) selo('Somente leitura', t.aviso),
                  if (rec.start) selo('Gravando', t.perigo),
                  if (privativo.isNotEmpty) selo('Privacidade ativa', t.destaque),
                  if (fundoOculto) selo('Fundo oculto', t.destaque),
                  if (travaTudo || travaTeclado || travaMouse)
                    selo('Entrada travada', t.aviso),
                ];
                if (selos.isEmpty) return const SizedBox.shrink();
                return Wrap(spacing: 6, runSpacing: 6, children: selos);
              }),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _construirPlaybooks(
      BuildContext context, String plataforma, List<H3Playbook> playbooks) {
    final t = H3Tokens.of(context);
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(
          'Abre um terminal na máquina e executa os passos em sequência. '
          'Evite mover mouse ou teclado durante a digitação.',
          style: TextStyle(color: t.apagado, fontSize: 11.5),
        ),
      ),
      for (final p in playbooks) _itemPlaybook(t, plataforma, p),
    ];
  }

  Widget _itemPlaybook(H3Tokens t, String plataforma, H3Playbook p) {
    final detalhe =
        p.admin ? '${p.descricao} · Requer admin (UAC)' : p.descricao;
    return _item(
      t,
      p.admin ? Icons.admin_panel_settings_outlined : Icons.play_arrow_rounded,
      p.titulo,
      detalhe,
      () => _executarPlaybookComConfirmacao(plataforma, p),
      cor: p.admin ? t.aviso : t.destaque,
    );
  }

  void _executarPlaybookComConfirmacao(String plataforma, H3Playbook p) {
    if (p.confirmar == null) {
      executarPlaybook(ffi.sessionId, p, plataforma);
      return;
    }
    ffi.dialogManager.show((setState, close, context) {
      submit() {
        close();
        executarPlaybook(ffi.sessionId, p, plataforma);
      }

      return CustomAlertDialog(
        title: Text(p.titulo),
        content: Text(p.confirmar!),
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('OK', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: close,
      );
    });
  }

  String _normalizar(String texto) {
    const com = 'áàâãäéèêëíìîïóòôõöúùûüç';
    const sem = 'aaaaaeeeeiiiiooooouuuuc';
    var r = texto.toLowerCase();
    for (var i = 0; i < com.length; i++) {
      r = r.replaceAll(com[i], sem[i]);
    }
    return r;
  }

  Widget _titulo(H3Tokens t, String texto) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 8),
        child: Text(texto.toUpperCase(),
            style: TextStyle(
                color: t.apagado,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6)),
      );

  Widget _icone(H3Tokens t, IconData icone, {Color? cor, bool ativo = false}) =>
      Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
            color: ativo ? t.linha2 : t.painel2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: ativo ? t.destaque : t.linha)),
        child: Icon(icone, color: cor ?? t.destaque, size: 18),
      );

  Widget _chave(H3Tokens t, IconData icone, String titulo, String detalhe,
          bool valor, ValueChanged<bool> aoMudar) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: _icone(t, icone, ativo: valor),
        title: Text(titulo,
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w700)),
        subtitle:
            Text(detalhe, style: TextStyle(color: t.apagado, fontSize: 11)),
        trailing: Switch(
          value: valor,
          activeColor: t.destaque,
          onChanged: aoMudar,
        ),
        onTap: () => aoMudar(!valor),
      );

  Widget _chaveWidget(H3Tokens t, IconData icone, Widget titulo, bool valor,
          ValueChanged<bool>? aoMudar) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: _icone(t, icone, ativo: valor),
        title: DefaultTextStyle.merge(
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w700),
            child: titulo),
        trailing: Switch(
          value: valor,
          activeColor: t.destaque,
          onChanged: aoMudar,
        ),
        onTap: aoMudar == null ? null : () => aoMudar(!valor),
      );

  Widget _item(H3Tokens t, IconData icone, String titulo, String detalhe,
          VoidCallback acao,
          {Color? cor, bool ativo = false}) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: _icone(t, icone, cor: cor, ativo: ativo),
        title: Text(titulo,
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w700)),
        subtitle:
            Text(detalhe, style: TextStyle(color: t.apagado, fontSize: 11)),
        onTap: acao,
      );
}
