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
    int linhas = 4}) {
  final texto = TextEditingController();
  ffi.dialogManager.show((setState, close, context) {
    submit() {
      final v = texto.text.trim();
      if (v.isEmpty) return;
      close();
      aoEnviar(v);
    }

    return CustomAlertDialog(
      title: Text(titulo),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: texto,
              autofocus: true,
              minLines: linhas,
              maxLines: linhas * 2),
          const SizedBox(height: 8),
          Text(dica,
              style:
                  TextStyle(color: H3Tokens.of(context).apagado, fontSize: 12)),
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

void notificarH3(FFI ffi) => _pedirTexto(ffi,
    titulo: 'Notificar o usuário',
    dica: 'A mensagem aparece no chat da máquina acessada.',
    aoEnviar: (v) =>
        bind.sessionSendChat(sessionId: ffi.sessionId, text: v));

void scriptH3(FFI ffi) {
  final windows = ffi.ffiModel.pi.platform == kPeerPlatformWindows;
  _pedirTexto(ffi,
      titulo: windows ? 'Script (PowerShell)' : 'Script (Terminal)',
      dica: 'Abre um terminal na máquina e digita linha a linha. '
          'Não use o teclado nem o mouse até terminar.',
      linhas: 6,
      aoEnviar: (v) => executarScript(
          ffi.sessionId, v, ffi.ffiModel.pi.platform));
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
