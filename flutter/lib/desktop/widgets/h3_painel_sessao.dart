import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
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

/// Menu lateral com as ações da sessão. Reaproveita `toolbarControls` para
/// que as regras de permissão sejam as mesmas do menu da barra.
class H3PainelSessao extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return Obx(() => ffi.h3PainelAberto.value
        ? Consumer<FfiModel>(
            builder: (context, _, __) => Obx(() {
                  // Reconstrói quando o modo privacidade muda.
                  PrivacyModeState.find(id).value;
                  return _painel(context);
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
    final blocos = <Widget>[];
    void bloco(IconData icone, String rotulo, VoidCallback? acao,
        {bool ativo = false}) {
      if (acao != null) blocos.add(_bloco(t, icone, rotulo, acao, ativo));
    }

    void rodar(H3Comando c) =>
        executarComandoRapido(ffi.sessionId, c, pi.platform);

    bloco(Icons.keyboard, 'Ctrl+Alt+Del',
        controles[kShortcutActionSendCtrlAltDel]);
    bloco(Icons.lock, 'Bloquear sessão', controles[kShortcutActionInsertLock]);
    bloco(Icons.restart_alt, 'Reiniciar PC',
        controles[kShortcutActionRestartRemote]);
    bloco(Icons.refresh, 'Atualizar', controles[kShortcutActionRefresh]);
    bloco(
        Icons.photo_camera, 'Captura', controles[kShortcutActionScreenshot]);
    if (bind.mainGetLocalOption(key: kOptionHideRecordingButton) != 'Y' &&
        (m.permissions['recording'] != false || ffi.recordingModel.start)) {
      blocos.add(ChangeNotifierProvider.value(
        value: ffi.recordingModel,
        child: Consumer<RecordingModel>(
            builder: (_, r, __) => _bloco(t, Icons.videocam,
                r.start ? 'Parar gravação' : 'Gravar sessão', r.toggle,
                r.start)),
      ));
    }
    final telaCheia = stateGlobal.fullscreen.isTrue;
    bloco(
        telaCheia ? Icons.fullscreen_exit : Icons.fullscreen,
        telaCheia ? 'Sair da tela cheia' : 'Tela cheia',
        () => stateGlobal.setFullscreen(!telaCheia));
    if (telaCheia && !isMacOS && !isWebDesktop) {
      bloco(
          Icons.minimize,
          'Minimizar',
          () => WindowController.fromWindowId(stateGlobal.windowId).minimize());
    }
    // Ações atendidas pelo agente só aparecem se a máquina já souber atendê-las.
    final agente = podeControlar && pi.platformAdditions[kH3Acoes] == true;
    final windows = pi.platform == kPeerPlatformWindows;
    if (agente && pi.platform != kPeerPlatformMacOS) {
      blocos.add(Obx(() {
        final oculto = ffi.h3FundoOculto.value;
        return _bloco(t, Icons.wallpaper, 'Plano de fundo', () {
          pedirAcaoH3(ffi, oculto ? 'mostrar-fundo' : 'ocultar-fundo');
          ffi.h3FundoOculto.value = !oculto;
        }, oculto);
      }));
    }
    bloco(Icons.notifications, 'Notificar', () => notificarH3(ffi));
    if (podeControlar &&
        (pi.platform == kPeerPlatformWindows ||
            pi.platform == kPeerPlatformMacOS)) {
      bloco(Icons.public, 'Abrir site', () => _abrirSite(rodar));
    }
    if (podeControlar) {
      bloco(Icons.integration_instructions, 'Script', () => scriptH3(ffi));
    }
    if (podeControlar && pi.platform == kPeerPlatformWindows) {
      bloco(Icons.monitor_heart, 'Tarefas',
          () => rodar(const H3Comando.executar('Tarefas', 'taskmgr')));
      bloco(Icons.terminal, 'PowerShell',
          () => rodar(const H3Comando.executar('PowerShell', 'powershell')));
    }
    if (podeControlar && m.permissions['clipboard'] != false) {
      bloco(
          Icons.content_paste,
          'Enviar cópia',
          () => bind.sessionToggleOption(
              sessionId: ffi.sessionId, value: 'h3-enviar-copia'));
      if (agente) {
        bloco(Icons.download, 'Trazer cópia',
            () => pedirAcaoH3(ffi, 'trazer-copia'));
      }
    }
    bloco(Icons.content_paste_go, 'Digitar cópia',
        controles[kShortcutActionSendClipboardKeystrokes]);
    if (agente) {
      bloco(Icons.group_add, 'Convidado', () => pedirAcaoH3(ffi, 'convite'));
    }
    if (m.isPeerAndroid) {
      bloco(
          Icons.phone_android,
          'Ações do celular',
          () => ffi.dialogManager.setMobileActionsOverlayVisible(
              !ffi.dialogManager.mobileActionsOverlayVisible.value));
    }
    if (kH3IaBuild && !isWeb) {
      bloco(Icons.smart_toy_outlined, 'Assistente IA',
          ffi.aiAgentModel.togglePanel);
    }

    final privacidade =
        toolbarPrivacyMode(PrivacyModeState.find(id), context, id, ffi);
    final travas = _travas(t);

    return Material(
      color: t.painel,
      elevation: 12,
      shape: Border(right: BorderSide(color: t.linha)),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(children: [
            Expanded(
              child: Text(pi.hostname,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: t.texto, fontWeight: FontWeight.w700)),
            ),
            IconButton(
              tooltip: translate('Close'),
              icon: Icon(Icons.close, color: t.apagado, size: 20),
              onPressed: () => ffi.h3PainelAberto.value = false,
            ),
          ]),
        ),
        Divider(height: 1, color: t.linha),
        Expanded(
          child: ListView(padding: const EdgeInsets.all(14), children: [
            _titulo(t, 'Controle remoto'),
            LayoutBuilder(builder: (context, c) {
              final cols = c.maxWidth < 260 ? 2 : 3;
              return GridView.count(
                crossAxisCount: cols,
                childAspectRatio: 1.15,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                children: blocos,
              );
            }),
            const SizedBox(height: 6),
            ...acoes(),
            if (privacidade.isNotEmpty || travas.isNotEmpty) ...[
              _titulo(t, 'Sessão'),
              for (final p in privacidade)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  activeColor: t.destaque,
                  title: DefaultTextStyle.merge(
                      style: TextStyle(color: t.texto, fontSize: 13),
                      child: p.child),
                  value: p.value,
                  onChanged: p.onChanged,
                ),
              ...travas,
            ],
            _titulo(t, 'Ajustes'),
            ...ajustes(),
            _titulo(t, 'Arquivos'),
            if (podeControlar && m.permissions['file'] != false)
              _item(
                  t,
                  Icons.upload_file,
                  'Enviar arquivo',
                  'Vai para a Área de Trabalho · ou arraste e solte na tela',
                  () => escolherEEnviarH3(context, id, ffi)),
            _item(
                t,
                Icons.folder_open,
                'Arquivos da máquina',
                'Enviar, baixar e organizar arquivos da máquina',
                () => connect(context, id,
                    isFileTransfer: true,
                    connToken:
                        bind.sessionGetConnToken(sessionId: ffi.sessionId))),
            _titulo(t, 'Conexão'),
            _item(
                t,
                Icons.sync,
                'Reiniciar conexão',
                'Reconecta a sessão de tela',
                () => ffi.ffiModel
                    .reconnect(ffi.dialogManager, ffi.sessionId, false)),
            if (agente && windows && m.permissions['restart'] != false) ...[
              _item(
                  t,
                  Icons.restart_alt,
                  'Reiniciar agente',
                  'Reinicia o serviço do agente de tela',
                  () => confirmarAcaoH3(
                      ffi,
                      'reiniciar-servico',
                      'Reiniciar agente',
                      'A sessão vai cair por alguns segundos. Continuar?')),
              _item(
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
            ],
            _item(t, Icons.close_rounded, 'Encerrar sessão',
                'Desconecta desta máquina', () async {
              if (await showConnEndAuditDialogCloseCanceled(ffi: ffi)) return;
              closeConnection(id: id);
            }, cor: t.perigo),
          ]),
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
        Obx(() => SwitchListTile(
              contentPadding: EdgeInsets.zero,
              activeColor: t.destaque,
              secondary: Icon(icone, color: t.destaque),
              title:
                  Text(titulo, style: TextStyle(color: t.texto, fontSize: 13)),
              subtitle: Text(detalhe,
                  style: TextStyle(color: t.apagado, fontSize: 11)),
              value: estado.value,
              onChanged: (v) {
                bind.sessionToggleOption(
                    sessionId: ffi.sessionId, value: v ? ligar : desligar);
                estado.value = v;
              },
            ));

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

  Widget _titulo(H3Tokens t, String texto) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 8),
        child: Text(texto.toUpperCase(),
            style: TextStyle(
                color: t.apagado,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6)),
      );

  Widget _bloco(H3Tokens t, IconData icone, String rotulo, VoidCallback acao,
          bool ativo) =>
      Material(
        color: ativo ? t.linha2 : t.painel2,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: t.linha)),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: acao,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icone, color: t.destaque, size: 22),
                  const SizedBox(height: 6),
                  Text(rotulo,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: t.texto,
                          fontSize: 11,
                          fontWeight: FontWeight.w600)),
                ]),
          ),
        ),
      );

  Widget _item(H3Tokens t, IconData icone, String titulo, String detalhe,
          VoidCallback acao,
          {Color? cor}) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
              color: t.painel2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: t.linha)),
          child: Icon(icone, color: cor ?? t.destaque, size: 18),
        ),
        title: Text(titulo,
            style: TextStyle(
                color: t.texto, fontSize: 13, fontWeight: FontWeight.w700)),
        subtitle:
            Text(detalhe, style: TextStyle(color: t.apagado, fontSize: 11)),
        onTap: acao,
      );
}
