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
  int _aba = 0;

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
    final itensRapidos = <Widget>[];
    void rapido(IconData icone, String label, VoidCallback? fn,
        {bool ativo = false, Color? corAtiva}) {
      if (fn != null) {
        itensRapidos.add(
            _acaoRapida(t, icone, label, fn, ativo: ativo, corAtiva: corAtiva));
      }
    }

    rapido(Icons.keyboard_rounded, 'Ctrl+Alt+Del',
        controles[kShortcutActionSendCtrlAltDel]);
    rapido(Icons.lock_rounded, 'Bloquear', controles[kShortcutActionInsertLock]);
    rapido(Icons.photo_camera_rounded, 'Capturar',
        controles[kShortcutActionScreenshot]);
    if (bind.mainGetLocalOption(key: kOptionHideRecordingButton) != 'Y' &&
        (m.permissions['recording'] != false || ffi.recordingModel.start)) {
      itensRapidos.add(
        ChangeNotifierProvider.value(
          value: ffi.recordingModel,
          child: Consumer<RecordingModel>(
            builder: (_, r, __) => _acaoRapida(
              t,
              r.start ? Icons.stop_circle_rounded : Icons.videocam_rounded,
              r.start ? 'Parar vídeo' : 'Gravar',
              r.toggle,
              ativo: r.start,
              corAtiva: t.perigo,
            ),
          ),
        ),
      );
    }
    rapido(Icons.refresh_rounded, 'Atualizar', controles[kShortcutActionRefresh]);
    final telaCheia = stateGlobal.fullscreen.isTrue;
    rapido(
      telaCheia ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      telaCheia ? 'Sair cheia' : 'Tela cheia',
      () => stateGlobal.setFullscreen(!telaCheia),
      ativo: telaCheia,
    );

    final itensFerramentas = <({String busca, Widget widget})>[];
    final itensSuporte = <({String busca, Widget widget})>[];
    void ferramenta(IconData icone, String titulo, String detalhe,
        VoidCallback? fn,
        {bool ativo = false}) {
      if (fn != null) {
        itensFerramentas.add((
          busca: _normalizar('$titulo $detalhe'),
          widget: _item(t, icone, titulo, detalhe, fn, ativo: ativo),
        ));
      }
    }

    void suporte(IconData icone, String titulo, String detalhe, VoidCallback? fn,
        {bool ativo = false}) {
      if (fn != null) {
        itensSuporte.add((
          busca: _normalizar('$titulo $detalhe'),
          widget: _item(t, icone, titulo, detalhe, fn, ativo: ativo),
        ));
      }
    }

    void rodar(H3Comando c) =>
        executarComandoRapido(ffi.sessionId, c, pi.platform);

    if (podeControlar) {
      final playbooks = playbooksPara(pi.platform);
      if (playbooks.isNotEmpty) {
        ferramenta(
            Icons.playlist_play_rounded,
            'Playbooks rápidos',
            'Automações guiadas de diagnóstico e reparo',
            () => _abrirSub('Playbooks rápidos',
                (ctx) => _construirPlaybooks(ctx, pi.platform, playbooks)),
            ativo: false);
      }
      ferramenta(
          Icons.health_and_safety_outlined,
          'Diagnóstico rápido',
          'Exibe CPU, RAM, disco e rede em 1 clique',
          () => _diagnosticoRapido(pi.platform));
      ferramenta(Icons.integration_instructions_rounded, 'Executar script',
          'Digita comandos no terminal remoto', () => scriptH3(ffi));
    }
    if (podeControlar &&
        (pi.platform == kPeerPlatformWindows ||
            pi.platform == kPeerPlatformMacOS)) {
      ferramenta(Icons.public_rounded, 'Abrir site',
          'Abre um endereço http(s) na máquina', () => _abrirSite(rodar));
    }
    if (podeControlar && pi.platform == kPeerPlatformWindows) {
      ferramenta(
          Icons.monitor_heart_outlined,
          'Gerenciador de Tarefas',
          'Abre o Gerenciador de Tarefas',
          () => rodar(const H3Comando.executar('Tarefas', 'taskmgr')));
      ferramenta(
          Icons.terminal_rounded,
          'PowerShell',
          'Abre o terminal PowerShell',
          () => rodar(const H3Comando.executar('PowerShell', 'powershell')));
    }
    if (kH3IaBuild && !isWeb) {
      ferramenta(Icons.smart_toy_outlined, 'Assistente IA',
          'Abre o painel do assistente', ffi.aiAgentModel.togglePanel);
    }

    // Ações atendidas pelo agente só aparecem se a máquina já souber atendê-las.
    final agente = podeControlar && pi.platformAdditions[kH3Acoes] == true;
    final windows = pi.platform == kPeerPlatformWindows;
    if (podeControlar && m.permissions['clipboard'] != false) {
      suporte(
          Icons.content_paste_rounded,
          'Enviar cópia',
          'Envia sua área de transferência',
          () => bind.sessionToggleOption(
              sessionId: ffi.sessionId, value: 'h3-enviar-copia'));
      if (agente) {
        suporte(Icons.download_rounded, 'Trazer cópia',
            'Copia o texto selecionado na máquina',
            () => pedirAcaoH3(ffi, 'trazer-copia'));
      }
    }
    suporte(Icons.content_paste_go_rounded, 'Digitar cópia',
        'Digita o texto copiado como teclas',
        controles[kShortcutActionSendClipboardKeystrokes]);
    suporte(Icons.notifications_outlined, 'Notificar usuário',
        'Envia um aviso no chat da máquina', () => notificarH3(ffi));
    if (agente) {
      suporte(Icons.group_add_outlined, 'Convidar técnico',
          'Gera convite para outra pessoa acessar',
          () => pedirAcaoH3(ffi, 'convite'));
    }
    if (m.isPeerAndroid) {
      suporte(
          Icons.phone_android_rounded,
          'Ações do celular',
          'Botões de navegação e volume',
          () => ffi.dialogManager.setMobileActionsOverlayVisible(
              !ffi.dialogManager.mobileActionsOverlayVisible.value));
    }
    suporte(Icons.restart_alt_rounded, 'Reiniciar PC',
        'Reinicia o computador remoto',
        controles[kShortcutActionRestartRemote]);
    if (telaCheia && !isMacOS && !isWebDesktop) {
      suporte(
          Icons.minimize_rounded,
          'Minimizar janela',
          'Recolhe a janela da sessão',
          () => WindowController.fromWindowId(stateGlobal.windowId).minimize());
    }

    final privacidade =
        toolbarPrivacyMode(PrivacyModeState.find(id), context, id, ffi);
    final travas = _travas(t);
    final acoesExtras = widget.acoes();
    final ajustesLista = widget.ajustes();

    final itensPrivacidade = <Widget>[
      if (agente && pi.platform != kPeerPlatformMacOS)
        Obx(() {
          final oculto = ffi.h3FundoOculto.value;
          return _chave(
              t,
              Icons.wallpaper_rounded,
              'Ocultar plano de fundo',
              'Deixa o fundo neutro durante o suporte',
              oculto, (v) {
            pedirAcaoH3(ffi, v ? 'ocultar-fundo' : 'mostrar-fundo');
            ffi.h3FundoOculto.value = v;
          });
        }),
      for (final p in privacidade)
        _chaveWidget(
            t, Icons.visibility_off_outlined, p.child, p.value, p.onChanged),
      ...travas,
    ];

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
            Icons.sync_rounded,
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
              Icons.restart_alt_rounded,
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
              Icons.medical_services_outlined,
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
    ];

    final termo = _normalizar(_busca.trim());
    final playbooks =
        podeControlar ? playbooksPara(pi.platform) : const <H3Playbook>[];
    final resultadosBusca = termo.isEmpty
        ? const <Widget>[]
        : <Widget>[
            if ('ctrl alt del seguranca'.contains(termo) &&
                controles[kShortcutActionSendCtrlAltDel] != null)
              _item(
                  t,
                  Icons.keyboard_rounded,
                  'Ctrl+Alt+Del',
                  'Envia combinação de segurança',
                  controles[kShortcutActionSendCtrlAltDel]!),
            if ('bloquear sessao tela'.contains(termo) &&
                controles[kShortcutActionInsertLock] != null)
              _item(
                  t,
                  Icons.lock_rounded,
                  'Bloquear sessão',
                  'Bloqueia a tela do usuário remoto',
                  controles[kShortcutActionInsertLock]!),
            if ('capturar tela screenshot print'.contains(termo) &&
                controles[kShortcutActionScreenshot] != null)
              _item(
                  t,
                  Icons.photo_camera_rounded,
                  'Capturar tela',
                  'Salva uma captura da tela',
                  controles[kShortcutActionScreenshot]!),
            if ('atualizar tela refresh recarregar'.contains(termo) &&
                controles[kShortcutActionRefresh] != null)
              _item(
                  t,
                  Icons.refresh_rounded,
                  'Atualizar tela',
                  'Recarrega a imagem da sessão',
                  controles[kShortcutActionRefresh]!),
            if ('tela cheia fullscreen expandir janela'.contains(termo))
              _chave(
                  t,
                  telaCheia
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  'Tela cheia',
                  'Expande a janela da sessão',
                  telaCheia,
                  (v) => stateGlobal.setFullscreen(v)),
            for (final i in itensFerramentas)
              if (i.busca.contains(termo)) i.widget,
            for (final i in itensSuporte)
              if (i.busca.contains(termo)) i.widget,
            for (final p in playbooks)
              if (_normalizar('${p.titulo} ${p.descricao}').contains(termo))
                _itemPlaybook(t, pi.platform, p),
            if ('comandos rapidos atalhos terminais cmd regedit servicos diagnostico controle'
                .contains(termo))
              ...acoesExtras,
            if ('modo privacidade ocultar tela fundo papel parede'.contains(termo))
              ...itensPrivacidade,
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
      elevation: 16,
      shape: Border(right: BorderSide(color: t.linha)),
      child: Column(children: [
        _cabecalho(t, m),
        if (_subtitulo == null) _barraBusca(t),
        if (_subtitulo == null && termo.isEmpty) _barraAbas(t),
        Expanded(
          child: IndexedStack(
            index: _subtitulo != null && _construirSub != null ? 1 : 0,
            children: [
              if (termo.isNotEmpty)
                ListView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                  children: resultadosBusca.isEmpty
                      ? [
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 32),
                            child: Text(
                              'Nenhuma função encontrada para "$_busca".',
                              textAlign: TextAlign.center,
                              style:
                                  TextStyle(color: t.apagado, fontSize: 12),
                            ),
                          ),
                        ]
                      : [
                          _grupo(t, 'Resultados', resultadosBusca),
                        ],
                )
              else
                ListView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                  children: [
                    if (_aba == 0) ...[
                      if (itensRapidos.isNotEmpty) ...[
                        _gradeRapida(itensRapidos),
                        const SizedBox(height: 12),
                      ],
                      if (itensFerramentas.isNotEmpty || acoesExtras.isNotEmpty)
                        _grupo(t, 'Ferramentas e automação', [
                          for (final i in itensFerramentas) i.widget,
                          ...acoesExtras,
                        ]),
                      if (itensSuporte.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        _grupo(t, 'Área de transferência e suporte', [
                          for (final i in itensSuporte) i.widget,
                        ]),
                      ],
                    ] else if (_aba == 1) ...[
                      if (itensPrivacidade.isNotEmpty) ...[
                        _grupo(t, 'Privacidade e travas', itensPrivacidade),
                        const SizedBox(height: 12),
                      ],
                      if (ajustesLista.isNotEmpty) ...[
                        _grupo(t, 'Tela, entrada e comunicação', ajustesLista),
                        const SizedBox(height: 12),
                      ],
                      if (itensArquivos.isNotEmpty)
                        _grupo(t, 'Arquivos', [
                          for (final i in itensArquivos) i.widget,
                        ]),
                    ] else ...[
                      _grupo(t, 'Conexão e agente', [
                        for (final i in itensConexao) i.widget,
                      ]),
                    ],
                  ],
                ),
              if (_subtitulo != null && _construirSub != null)
                Theme(
                  data: Theme.of(context).copyWith(
                    dividerTheme: DividerThemeData(
                      color: t.linha,
                      thickness: 1,
                      space: 16,
                    ),
                  ),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                    children: _construirSub!(context),
                  ),
                )
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
        if (_subtitulo == null) _rodape(t),
      ]),
    );
  }

  Widget _cabecalho(H3Tokens t, FfiModel m) {
    if (_subtitulo != null) {
      return Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: t.linha)),
        ),
        child: Row(children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: _fecharSub,
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: t.painel2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.linha),
              ),
              child: Icon(Icons.arrow_back_rounded, color: t.texto, size: 18),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Menu da sessão',
                    style: TextStyle(color: t.apagado, fontSize: 10.5)),
                Text(_subtitulo!,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: t.texto,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          IconButton(
            tooltip: translate('Close'),
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, color: t.apagado, size: 18),
            onPressed: () {
              _fecharSub();
              ffi.h3PainelAberto.value = false;
            },
          ),
        ]),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.linha)),
      ),
      child: _resumoSessao(t, m),
    );
  }

  Widget _barraBusca(H3Tokens t) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: _buscaCtrl,
          onChanged: (v) => setState(() => _busca = v),
          style: TextStyle(color: t.texto, fontSize: 12.5),
          decoration: InputDecoration(
            hintText: 'Buscar função...',
            hintStyle: TextStyle(color: t.apagado, fontSize: 12.5),
            prefixIcon: Icon(Icons.search_rounded, color: t.apagado, size: 17),
            suffixIcon: _busca.isNotEmpty
                ? IconButton(
                    icon: Icon(Icons.close_rounded, color: t.apagado, size: 15),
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
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: t.linha),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: t.linha),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: t.destaque),
            ),
          ),
        ),
      ),
    );
  }

  Widget _barraAbas(H3Tokens t) {
    const abas = [
      (icone: Icons.bolt_rounded, label: 'Ações'),
      (icone: Icons.tune_rounded, label: 'Sessão'),
      (icone: Icons.dns_outlined, label: 'Sistema'),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: t.painel2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: t.linha),
        ),
        child: Row(
          children: [
            for (var i = 0; i < abas.length; i++)
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: () => setState(() => _aba = i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    decoration: BoxDecoration(
                      color: _aba == i
                          ? t.destaque.withOpacity(0.16)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                      border: _aba == i
                          ? Border.all(color: t.destaque.withOpacity(0.4))
                          : null,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(abas[i].icone,
                            size: 14,
                            color: _aba == i ? t.destaque : t.apagado),
                        const SizedBox(width: 5),
                        Text(
                          abas[i].label,
                          style: TextStyle(
                            color: _aba == i ? t.destaque : t.apagado,
                            fontSize: 12,
                            fontWeight:
                                _aba == i ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _gradeRapida(List<Widget> itens) {
    return LayoutBuilder(
      builder: (_, c) {
        const gap = 8.0;
        final w = (c.maxWidth - gap * 2) / 3;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final item in itens) SizedBox(width: w, child: item),
          ],
        );
      },
    );
  }

  Widget _acaoRapida(
      H3Tokens t, IconData icone, String label, VoidCallback aoTocar,
      {bool ativo = false, Color? corAtiva}) {
    final cor = ativo ? (corAtiva ?? t.destaque) : t.destaque;
    return Material(
      color: ativo ? cor.withOpacity(0.14) : t.painel2,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: aoTocar,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: ativo ? cor.withOpacity(0.55) : t.linha),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icone, size: 19, color: cor),
              const SizedBox(height: 5),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ativo ? cor : t.texto,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _grupo(H3Tokens t, String titulo, List<Widget> filhos) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 6),
          child: Text(
            titulo,
            style: TextStyle(
              color: t.apagado,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: t.painel2,
            borderRadius: BorderRadius.circular(H3Raios.md),
            border: Border.all(color: t.linha),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < filhos.length; i++) ...[
                if (i > 0) Divider(height: 1, thickness: 1, color: t.linha),
                filhos[i],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _rodape(H3Tokens t) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.linha)),
      ),
      child: SizedBox(
        width: double.infinity,
        child: Material(
          color: t.perigo.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () async {
              if (await showConnEndAuditDialogCloseCanceled(ffi: ffi)) {
                return;
              }
              closeConnection(id: id);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: t.perigo.withOpacity(0.35)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.power_settings_new_rounded,
                      size: 16, color: t.perigo),
                  const SizedBox(width: 7),
                  Text(
                    'Encerrar sessão',
                    style: TextStyle(
                      color: t.perigo,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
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

    return Column(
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
                      fontSize: 13.5,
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
            icon: Icon(_copiado ? Icons.check_rounded : Icons.copy_rounded,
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
          IconButton(
            tooltip: translate('Close'),
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, color: t.apagado, size: 18),
            onPressed: () {
              _fecharSub();
              ffi.h3PainelAberto.value = false;
            },
          ),
        ]),
        const SizedBox(height: 8),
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
              return Wrap(spacing: 5, runSpacing: 5, children: selos);
            }),
          ),
        ),
      ],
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

  Widget _icone(H3Tokens t, IconData icone, {Color? cor, bool ativo = false}) {
    final c = cor ?? t.destaque;
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: ativo ? c.withOpacity(0.18) : c.withOpacity(0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icone, color: c, size: 17),
    );
  }

  Widget _chave(H3Tokens t, IconData icone, String titulo, String detalhe,
          bool valor, ValueChanged<bool> aoMudar) =>
      ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: _icone(t, icone, ativo: valor),
        title: Text(titulo,
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w600)),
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
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: _icone(t, icone, ativo: valor),
        title: DefaultTextStyle.merge(
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w600),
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
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: _icone(t, icone, cor: cor, ativo: ativo),
        title: Text(titulo,
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w600)),
        subtitle:
            Text(detalhe, style: TextStyle(color: t.apagado, fontSize: 11)),
        onTap: acao,
      );
}
