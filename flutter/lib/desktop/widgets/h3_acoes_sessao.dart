import 'dart:convert';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/h3_estilo.dart';
import '../../consts.dart';
import '../../models/h3_comandos_rapidos.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';

/// Arquivos aguardando a janela de arquivos de [id] para ir à Área de Trabalho da máquina.
String chaveEnvioH3(String id) => 'h3-enviar-$id';

/// Anunciado pelo agente que atende as ações do menu lateral (`h3-acao:`).
const kH3Acoes = 'h3_acoes';

void pedirAcaoH3(FFI ffi, String nome) => bind.sessionToggleOption(
    sessionId: ffi.sessionId, value: 'h3-acao:$nome');

Future<void> escolherEEnviarH3(BuildContext context, String id, FFI ffi) async {
  final r = await FilePicker.platform.pickFiles(allowMultiple: true);
  if (r == null) return;
  await _enviarH3(context, id, ffi, r.paths.whereType<String>().toList());
}

Future<void> _enviarH3(
    BuildContext context, String id, FFI ffi, List<String> caminhos) async {
  if (caminhos.isEmpty) return;
  await bind.mainSetLocalOption(
      key: chaveEnvioH3(id), value: jsonEncode(caminhos));
  connect(context, id,
      isFileTransfer: true,
      connToken: bind.sessionGetConnToken(sessionId: ffi.sessionId));
}

/// Soltar arquivos sobre a tela remota envia para a Área de Trabalho.
class H3SoltarArquivos extends StatelessWidget {
  final String id;
  final FFI ffi;
  final Widget child;
  const H3SoltarArquivos(
      {Key? key, required this.id, required this.ffi, required this.child})
      : super(key: key);

  @override
  Widget build(BuildContext context) => DropTarget(
        onDragDone: (d) {
          if (ffi.ffiModel.permissions['file'] == false ||
              ffi.ffiModel.viewOnly) {
            return;
          }
          _enviarH3(context, id, ffi, d.files.map((f) => f.path).toList());
        },
        child: child,
      );
}

/// Pede um texto e só chama [aoEnviar] se houver conteúdo.
void _pedirTexto(FFI ffi,
    {required String titulo,
    required String dica,
    required void Function(String) aoEnviar,
    List<({String rotulo, String texto})> sugestoes = const [],
    int linhas = 4}) {
  final texto = TextEditingController();
  ffi.dialogManager.show((setState, close, context) {
    final t = H3Tokens.of(context);
    submit() {
      final v = texto.text.trim();
      if (v.isEmpty) return;
      close();
      aoEnviar(v);
    }

    return CustomAlertDialog(
      title: Text(titulo),
      content: SizedBox(
        width: 440,
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                  controller: texto,
                  autofocus: true,
                  minLines: linhas,
                  maxLines: linhas * 2),
              if (sugestoes.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in sugestoes)
                      ActionChip(
                        label: Text(s.rotulo,
                            style: TextStyle(fontSize: 11, color: t.texto)),
                        backgroundColor: t.painel2,
                        side: BorderSide(color: t.linha2),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          texto.text = s.texto;
                          texto.selection =
                              TextSelection.collapsed(offset: s.texto.length);
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Text(dica, style: TextStyle(color: t.apagado, fontSize: 12)),
            ]),
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onCancel: close,
    );
  });
}

const _mensagensRapidasH3 = <({String rotulo, String texto})>[
  (
    rotulo: 'Iniciando suporte',
    texto: 'Olá! Estou iniciando o suporte técnico neste computador.'
  ),
  (
    rotulo: 'Aceitar UAC',
    texto:
        'Por favor, clique em "Sim" na janela de permissão que apareceu na tela.'
  ),
  (
    rotulo: 'Vai reiniciar',
    texto:
        'Vou reiniciar o computador agora. Aguarde cerca de 1 minuto para reconectar.'
  ),
  (
    rotulo: 'Concluído',
    texto: 'Atendimento concluído! Posso encerrar o acesso remoto?'
  ),
];

void notificarH3(FFI ffi) => _pedirTexto(ffi,
    titulo: 'Notificar o usuário',
    dica: 'A mensagem aparece no chat da máquina acessada.',
    sugestoes: _mensagensRapidasH3,
    aoEnviar: (v) =>
        bind.sessionSendChat(sessionId: ffi.sessionId, text: v));

void scriptH3(FFI ffi) {
  final plataforma = ffi.ffiModel.pi.platform;
  final windows = plataforma == kPeerPlatformWindows;
  final snippets = [
    for (final s in snippetsScriptPara(plataforma))
      (rotulo: s.rotulo, texto: s.codigo),
  ];
  _pedirTexto(ffi,
      titulo: windows ? 'Script (PowerShell)' : 'Script (Terminal)',
      dica: 'Abre um terminal na máquina e digita linha a linha. '
          'Não use o teclado nem o mouse até terminar.',
      sugestoes: snippets,
      linhas: 6,
      aoEnviar: (v) => executarScript(ffi.sessionId, v, plataforma));
}

/// Confirma uma ação que derruba a sessão antes de pedi-la ao agente.
void confirmarAcaoH3(FFI ffi, String acao, String titulo, String aviso) {
  ffi.dialogManager.show((setState, close, context) {
    submit() {
      close();
      pedirAcaoH3(ffi, acao);
    }

    return CustomAlertDialog(
      title: Text(titulo),
      content: Text(aviso),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}
