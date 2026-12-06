import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../common.dart' hide Dialog;
import '../../models/model.dart';
import '../../models/platform_model.dart';
import 'h3_home_layout.dart';

/// Programas e certificados da máquina [id], por uma conexão de arquivos sem tela.
Future<void> abrirGerenciarH3(
        BuildContext context, String id, String nome, String senha) =>
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 620),
          child: _H3Gerenciar(id: id, nome: nome, senha: senha),
        ),
      ),
    );

class _H3Gerenciar extends StatefulWidget {
  final String id;
  final String nome;
  final String senha;
  const _H3Gerenciar(
      {required this.id, required this.nome, required this.senha});

  @override
  State<_H3Gerenciar> createState() => _H3GerenciarState();
}

class _H3GerenciarState extends State<_H3Gerenciar> {
  final _ffi = FFI(null);
  final _overlay = OverlayKeyState();
  late final _entrada = OverlayEntry(builder: (_) => _conteudo());
  final _busca = TextEditingController();
  List<Map<String, dynamic>>? _programas;
  List<Map<String, dynamic>>? _certificados;
  bool _certs = false;
  bool _conectado = false;
  String _andamento = '';
  String _erro = '';

  @override
  void initState() {
    super.initState();
    _ffi.dialogManager.setOverlayState(_overlay);
    _ffi.ffiModel.aoGerenciar = _resposta;
    _ffi.start(widget.id, isFileTransfer: true, password: widget.senha);
    _ffi.ffiModel.pi.isSet.listen((_) => _aoMudar());
  }

  @override
  void dispose() {
    _ffi.dialogManager.dismissAll();
    _ffi.close();
    _busca.dispose();
    super.dispose();
  }

  void _atualizar(VoidCallback mudanca) {
    if (!mounted) return;
    setState(mudanca);
    _entrada.markNeedsBuild();
  }

  void _aoMudar() {
    if (_conectado || !_ffi.ffiModel.pi.isSet.value) return;
    _conectado = true;
    _listar();
  }

  void _enviar(Map<String, dynamic> pedido) => bind.sessionToggleOption(
      sessionId: _ffi.sessionId, value: 'h3-gerenciar:${jsonEncode(pedido)}');

  void _listar() {
    _atualizar(() => _erro = '');
    _enviar({'acao': _certs ? 'g-certificados' : 'g-programas'});
  }

  void _agir(String descricao, Map<String, dynamic> pedido) {
    _atualizar(() {
      _andamento = descricao;
      _erro = '';
    });
    _enviar(pedido);
  }

  void _resposta(String acao, String texto) {
    String erro = '';
    List<Map<String, dynamic>>? lista;
    try {
      final v = jsonDecode(texto);
      erro = v['erro'] ?? '';
      if (erro.isEmpty &&
          (acao == 'g-programas' || acao == 'g-certificados')) {
        lista = (jsonDecode(v['valor']) as List)
            .cast<Map<String, dynamic>>()
            .toList();
      }
    } catch (_) {
      erro = 'Resposta inválida da máquina.';
    }
    if (lista != null) {
      _atualizar(() {
        if (acao == 'g-programas') {
          _programas = lista;
        } else {
          _certificados = lista;
        }
      });
      return;
    }
    _atualizar(() {
      _andamento = '';
      _erro = erro;
    });
    if (erro.isEmpty) {
      showToast('Concluído.');
      _listar();
    }
  }

  /// Pede texto opcional; devolve nulo se o técnico cancelar.
  Future<String?> _perguntar(String titulo, String dica,
      {bool oculto = false}) {
    final texto = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(titulo),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: texto,
            autofocus: true,
            obscureText: oculto,
            decoration: InputDecoration(helperText: dica, helperMaxLines: 4),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(c, texto.text),
              child: const Text('Continuar')),
        ],
      ),
    );
  }

  Future<void> _instalarPrograma() async {
    final r = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['msi', 'exe']);
    final arquivo = r?.files.single;
    if (arquivo?.path == null) return;
    final parametros = await _perguntar('Instalar ${arquivo!.name}',
        'Parâmetros silenciosos. Obrigatórios para .exe (ex.: /S ou /VERYSILENT); opcionais para .msi.');
    if (parametros == null) return;
    _agir('Enviando e instalando ${arquivo.name}…', {
      'acao': 'g-instalar',
      'caminho': arquivo.path,
      'parametros': parametros,
    });
  }

  Future<void> _desinstalar(Map<String, dynamic> p) async {
    final parametros = await _perguntar('Desinstalar ${p['nome']}?',
        'Deixe em branco. Preencha só se a máquina pedir parâmetros silenciosos.');
    if (parametros == null) return;
    _agir('Desinstalando ${p['nome']}…', {
      'acao': 'g-desinstalar',
      'chave': p['chave'],
      'parametros': parametros,
    });
  }

  Future<void> _instalarCertificado() async {
    final r = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['cer', 'crt', 'der', 'pfx', 'p12']);
    final arquivo = r?.files.single;
    if (arquivo?.path == null || !mounted) return;
    final loja = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Onde instalar o certificado?'),
        children: [
          for (final l in _lojas.entries)
            SimpleDialogOption(
                onPressed: () => Navigator.pop(c, l.key),
                child: Text(l.value)),
        ],
      ),
    );
    if (loja == null) return;
    var senha = '';
    final nome = arquivo!.name.toLowerCase();
    if (nome.endsWith('.pfx') || nome.endsWith('.p12')) {
      final v = await _perguntar(
          'Senha do certificado', 'Em branco se não houver.',
          oculto: true);
      if (v == null) return;
      senha = v;
    }
    _agir('Instalando ${arquivo.name}…', {
      'acao': 'g-cert-instalar',
      'caminho': arquivo.path,
      'loja': loja,
      'senha': senha,
    });
  }

  Future<void> _removerCertificado(Map<String, dynamic> c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: AlertDialog(
          title: const Text('Remover o certificado?'),
          content: Text(
              '${c['nome']}\n${_lojas[c['loja']]}\n\nRemover um certificado do Windows pode quebrar sites e programas, e não dá para desfazer.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('Cancelar')),
            TextButton(
                onPressed: () => Navigator.pop(d, true),
                child: Text('Remover', style: TextStyle(color: H3Cores.perigo))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    _agir('Removendo o certificado…', {
      'acao': 'g-cert-remover',
      'loja': c['loja'],
      'digital': c['digital'],
    });
  }

  static const _lojas = {
    'My': 'Pessoal (do computador)',
    'Root': 'Autoridades raiz confiáveis',
    'CA': 'Autoridades intermediárias',
    'TrustedPublisher': 'Fornecedores confiáveis',
  };

  @override
  Widget build(BuildContext context) =>
      Overlay(key: _overlay.key, initialEntries: [_entrada]);

  Widget _conteudo() {
    final ocupado = _andamento.isNotEmpty;
    final lista = _certs ? _certificados : _programas;
    final busca = _busca.text.toLowerCase();
    final itens = (lista ?? [])
        .where((i) => '${i['nome']}'.toLowerCase().contains(busca))
        .toList();
    return Material(
      color: H3Cores.painel,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(widget.nome,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: H3Cores.texto)),
            ),
            IconButton(
                tooltip: 'Fechar',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close)),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final certs in [false, true])
              ChoiceChip(
                label: Text(certs ? 'Certificados' : 'Programas'),
                selected: _certs == certs,
                onSelected: ocupado || !_conectado
                    ? null
                    : (_) {
                        _atualizar(() => _certs = certs);
                        _listar();
                      },
              ),
            ElevatedButton.icon(
              onPressed: ocupado || !_conectado
                  ? null
                  : _certs
                      ? _instalarCertificado
                      : _instalarPrograma,
              icon: const Icon(Icons.upload_file, size: 18),
              label: Text(
                  _certs ? 'Instalar certificado' : 'Instalar programa'),
            ),
            IconButton(
                tooltip: 'Atualizar a lista',
                onPressed: ocupado || !_conectado ? null : _listar,
                icon: const Icon(Icons.refresh)),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _busca,
            onChanged: (_) => _atualizar(() {}),
            decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search), hintText: 'Buscar pelo nome'),
          ),
          if (ocupado) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
            Text('$_andamento Não feche esta janela.',
                style: TextStyle(color: H3Cores.apagado)),
          ],
          if (_erro.isNotEmpty) ...[
            const SizedBox(height: 8),
            SelectableText(_erro, style: TextStyle(color: H3Cores.perigo)),
          ],
          const SizedBox(height: 8),
          Expanded(
            child: lista == null
                ? Center(
                    child: _erro.isEmpty
                        ? const CircularProgressIndicator()
                        : const SizedBox.shrink())
                : ListView.builder(
                    itemCount: itens.length,
                    itemBuilder: (_, i) {
                      final item = itens[i];
                      return ListTile(
                        dense: true,
                        title: Text('${item['nome']}',
                            style: TextStyle(color: H3Cores.texto)),
                        subtitle: Text(
                            _certs
                                ? '${_lojas[item['loja']]}\nVale até ${item['validade']}'
                                : '${item['versao']}  ${item['editor']}',
                            style: TextStyle(color: H3Cores.apagado)),
                        trailing: IconButton(
                          tooltip: _certs ? 'Remover' : 'Desinstalar',
                          icon: Icon(Icons.delete_outline,
                              color: H3Cores.perigo),
                          onPressed: ocupado
                              ? null
                              : () => _certs
                                  ? _removerCertificado(item)
                                  : _desinstalar(item),
                        ),
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}
