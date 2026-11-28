import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/widgets/h3_estilo.dart';
import '../../models/file_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import 'h3_acoes_sessao.dart';

const _kPastasSalvas = 'h3-pastas-salvas';

const _kPastasSalvasLocais = 'h3-pastas-salvas-locais';

/// Estado de navegação de um dos dois painéis.
class _Lado {
  final FileController ctrl;
  final String chaveSalvas;
  final filtro = TextEditingController();
  final caminho = TextEditingController();
  final filtroFoco = FocusNode();
  final listaFoco = FocusNode();
  final avancar = <String>[];
  var editandoCaminho = false;
  var unidades = <String>[];
  var unidadesPedidas = false;
  var salvas = <String>[];
  Entry? ancora;
  Entry? ultimoClique;
  var ultimoCliqueMs = 0;

  _Lado(this.ctrl, this.chaveSalvas);

  bool get local => ctrl.isLocal;
  SelectedItems get sel => ctrl.selectedItems;
  bool get windows => ctrl.options.value.isWindows;
  String get pasta => ctrl.directory.value.path;
  String get home => ctrl.options.value.home;

  void limparSelecao() {
    sel.clear();
    ancora = null;
  }

  void dispose() {
    filtro.dispose();
    caminho.dispose();
    filtroFoco.dispose();
    listaFoco.dispose();
  }
}

/// Gerenciador de arquivos de dois painéis: o computador do técnico à esquerda e
/// a máquina remota à direita, com a transferência entre eles no meio.
class H3ArquivosView extends StatefulWidget {
  final FFI ffi;
  final String peerId;
  const H3ArquivosView({Key? key, required this.ffi, required this.peerId})
      : super(key: key);

  @override
  State<H3ArquivosView> createState() => _H3ArquivosViewState();
}

class _H3ArquivosViewState extends State<H3ArquivosView> {
  late final _local = _Lado(_model.localController, _kPastasSalvasLocais);
  late final _remoto = _Lado(_model.remoteController, _kPastasSalvas);
  var _transferencias = false;
  var _qtdTarefas = 0;
  final _observadores = <Worker>[];
  late final Timer _envioPendente;

  FileModel get _model => widget.ffi.fileModel;
  JobController get _jobs => _model.jobController;
  H3Tokens get _t => H3Tokens.of(context);

  @override
  void initState() {
    super.initState();
    for (final l in [_local, _remoto]) {
      l.salvas = _lerSalvas(l);
      _observadores.add(ever(l.ctrl.directory, (_) {
        if (l.pasta.isNotEmpty) _carregarUnidades(l);
        if (mounted) setState(() {});
      }));
      if (l.pasta.isNotEmpty) _carregarUnidades(l);
    }
    _observadores.add(ever(_jobs.jobTable, (List<JobProgress> jobs) {
      if (jobs.length > _qtdTarefas && mounted) {
        setState(() => _transferencias = true);
      }
      _qtdTarefas = jobs.length;
    }));
    _envioPendente = Timer.periodic(
        const Duration(seconds: 1), (_) => _enviarPendentes());
  }

  /// Arquivos escolhidos ou soltos na tela de acesso: vão para a Área de Trabalho.
  void _enviarPendentes() {
    final chave = chaveEnvioH3(widget.peerId);
    final pedido = bind.mainGetLocalOption(key: chave);
    if (pedido.isEmpty || _remoto.home.isEmpty) return;
    bind.mainSetLocalOption(key: chave, value: '');
    final destino = DirectoryData(
        FileDirectory()
          ..path = PathUtil.join(_remoto.home, 'Desktop', _remoto.windows),
        _remoto.ctrl.options.value);
    try {
      _enviar(
          (jsonDecode(pedido) as List)
              .map((e) => _entradaLocal(e.toString()))
              .whereType<Entry>()
              .toList(),
          destino);
    } on FormatException catch (e) {
      debugPrint('Envio pendente inválido: $e');
    }
  }

  @override
  void dispose() {
    _envioPendente.cancel();
    for (final o in _observadores) {
      o.dispose();
    }
    _local.dispose();
    _remoto.dispose();
    super.dispose();
  }

  List<String> _lerSalvas(_Lado l) {
    try {
      final v = bind.mainGetLocalOption(key: l.chaveSalvas);
      if (v.isEmpty) return [];
      return (jsonDecode(v) as List).map((e) => e.toString()).toList();
    } catch (e) {
      debugPrint('Pastas salvas inválidas: $e');
      return [];
    }
  }

  Future<void> _gravarSalvas(_Lado l, List<String> salvas) async {
    setState(() => l.salvas = salvas);
    await bind.mainSetLocalOption(
        key: l.chaveSalvas, value: jsonEncode(salvas));
  }

  Future<void> _carregarUnidades(_Lado l) async {
    if (l.unidadesPedidas || !l.windows) return;
    l.unidadesPedidas = true;
    try {
      final fd = await _model.fileFetcher.fetchDirectory('/', l.local, false);
      if (!mounted) return;
      setState(() => l.unidades = fd.entries.map((e) => e.name).toList());
    } catch (e) {
      debugPrint('Falha ao listar unidades: $e');
      l.unidadesPedidas = false;
    }
  }

  Future<void> _abrir(_Lado l, String path) async {
    l.limparSelecao();
    l.filtro.clear();
    l.avancar.clear();
    await l.ctrl.openDirectory(path);
  }

  void _voltar(_Lado l) {
    if (l.ctrl.history.isEmpty) return;
    l.limparSelecao();
    l.avancar.add(l.pasta);
    l.ctrl.goBack();
  }

  Future<void> _seguir(_Lado l) async {
    if (l.avancar.isEmpty) return;
    l.limparSelecao();
    await l.ctrl.openDirectory(l.avancar.removeLast());
  }

  void _subir(_Lado l) {
    l.limparSelecao();
    l.avancar.clear();
    l.ctrl.goToParentDirectory();
  }

  List<Entry> _visiveis(_Lado l) {
    final busca = l.filtro.text.trim().toLowerCase();
    final todos = l.ctrl.directory.value.entries;
    if (busca.isEmpty) return todos;
    return todos.where((e) => e.name.toLowerCase().contains(busca)).toList();
  }

  void _clicar(_Lado l, Entry e, List<Entry> lista) {
    l.listaFoco.requestFocus();
    final agora = DateTime.now().millisecondsSinceEpoch;
    final duplo = l.ultimoClique?.path == e.path &&
        agora - l.ultimoCliqueMs < bind.getDoubleClickTime();
    l.ultimoClique = e;
    l.ultimoCliqueMs = agora;
    if (duplo && (e.isDirectory || e.isDrive)) {
      _abrir(l, e.path);
      return;
    }
    final teclado = HardwareKeyboard.instance;
    if (teclado.isShiftPressed && l.ancora != null) {
      final a = lista.indexWhere((x) => x.path == l.ancora!.path);
      final b = lista.indexOf(e);
      if (a >= 0) {
        l.sel.clear();
        for (final x in lista.sublist(a < b ? a : b, (a < b ? b : a) + 1)) {
          l.sel.add(x);
        }
      }
    } else if (teclado.isControlPressed || teclado.isMetaPressed) {
      _alternar(l, e);
    } else {
      l.sel.clear();
      l.sel.add(e);
      l.ancora = e;
    }
  }

  void _alternar(_Lado l, Entry e) {
    l.sel.items.contains(e) ? l.sel.remove(e) : l.sel.add(e);
    l.ancora = e;
  }

  /// Pasta que recebe a transferência: a única pasta marcada no painel de
  /// destino ou, sem ela, a pasta aberta nele.
  DirectoryData? _destino(_Lado l) {
    final marcados = l.sel.items;
    final path = marcados.length == 1 && marcados.first.isDirectory
        ? marcados.first.path
        : l.pasta;
    if (path.isEmpty || (l.windows && path == '/')) return null;
    return DirectoryData(
        FileDirectory()..path = path, l.ctrl.options.value);
  }

  void _transferir(_Lado de, _Lado para) {
    final destino = _destino(para);
    if (destino == null || !SelectedItems.valid(de.sel.items)) return;
    final itens = SelectedItems(isLocal: de.local);
    for (final e in de.sel.items) {
      itens.add(e);
    }
    de.limparSelecao();
    de.ctrl.sendFiles(itens, destino);
  }

  void _enviar(List<Entry> entradas, DirectoryData destino) {
    if (entradas.isEmpty) return;
    final itens = SelectedItems(isLocal: true);
    for (final e in entradas) {
      itens.add(e);
    }
    _model.localController.sendFiles(itens, destino);
  }

  Entry? _entradaLocal(String path) {
    try {
      final pasta = FileSystemEntity.isDirectorySync(path);
      return Entry()
        ..path = path
        ..name = path.split(Platform.pathSeparator).last
        ..entryType = pasta ? 0 : 4
        ..size = pasta ? 0 : File(path).lengthSync();
    } on FileSystemException catch (e) {
      showToast(e.message);
      return null;
    }
  }

  /// Arquivos arrastados do sistema para o painel remoto.
  void _soltar(Iterable<String> caminhos) {
    final pasta = _remoto.pasta;
    if (pasta.isEmpty || (_remoto.windows && pasta == '/')) return;
    _enviar(caminhos.map(_entradaLocal).whereType<Entry>().toList(),
        _remoto.ctrl.directoryData());
  }

  Future<void> _apagar(_Lado l) async {
    if (!SelectedItems.valid(l.sel.items)) return;
    await l.ctrl.removeAction(l.sel);
    l.limparSelecao();
  }

  void _renomear(_Lado l) {
    if (l.sel.items.length == 1) {
      l.ctrl.renameAction(l.sel.items.first, l.local);
    }
  }

  void _copiarCaminho(_Lado l) {
    Clipboard.setData(
        ClipboardData(text: l.sel.items.map((e) => e.path).join('\n')));
    showToast(translate('Copied'));
  }

  void _novaPasta(_Lado l) {
    final pasta = l.pasta;
    if (pasta.isEmpty || (l.windows && pasta == '/')) return;
    final nome = TextEditingController();
    String? erro;
    widget.ffi.dialogManager.show((setState, close, context) {
      submit() {
        final v = nome.text.trim();
        if (v.isEmpty) return;
        if (!PathUtil.validName(v, l.windows)) {
          setState(() => erro = translate('Invalid folder name'));
          return;
        }
        l.ctrl.createDir(PathUtil.join(pasta, v, l.windows));
        close();
      }

      return CustomAlertDialog(
        title: const Text('Nova pasta'),
        content: TextField(
          controller: nome,
          autofocus: true,
          decoration: InputDecoration(labelText: 'Nome', errorText: erro),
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

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _t.fundo,
      padding: const EdgeInsets.all(12),
      child: Column(children: [
        Expanded(
          child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _cartao(_painel(_local))),
                SizedBox(width: 128, child: _meio()),
                Expanded(
                    child: DropTarget(
                  onDragDone: (d) => _soltar(d.files.map((f) => f.path)),
                  child: _cartao(_painel(_remoto)),
                )),
              ]),
        ),
        const SizedBox(height: 10),
        _cartao(_barraTransferencias()),
      ]),
    );
  }

  Widget _cartao(Widget child) => Material(
        color: _t.painel,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: _t.linha)),
        child: child,
      );

  Widget _icone(IconData icone, String dica, VoidCallback? onPressed,
          {bool ativo = false}) =>
      IconButton(
        tooltip: dica,
        icon: Icon(icone, size: 18),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        color: ativo ? _t.destaque : _t.texto,
        disabledColor: _t.apagado.withOpacity(0.4),
        onPressed: onPressed,
      );

  Widget _meio() => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _botaoTransferir(_local, _remoto, 'Enviar', Icons.arrow_forward),
          const SizedBox(height: 22),
          _botaoTransferir(_remoto, _local, 'Baixar', Icons.arrow_back),
        ],
      );

  Widget _botaoTransferir(
      _Lado de, _Lado para, String rotulo, IconData icone) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Obx(() {
        final tem = SelectedItems.valid(de.sel.items);
        para.ctrl.directory.value;
        para.sel.items.length;
        final destino = _destino(para);
        final caminho = destino?.directory.path ?? '';
        final partes = caminho.split(RegExp(r'[\\/]'))
          ..removeWhere((p) => p.isEmpty);
        final nome = partes.isEmpty ? caminho : partes.last;
        return Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: double.infinity,
            height: 38,
            child: FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: _t.destaque,
                  foregroundColor: _t.destaqueTinta,
                  disabledBackgroundColor: _t.painel2,
                  disabledForegroundColor: _t.apagado,
                  padding: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8))),
              onPressed:
                  tem && destino != null ? () => _transferir(de, para) : null,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (de.local) ...[
                  Text(rotulo),
                  const SizedBox(width: 6),
                  Icon(icone, size: 16),
                ] else ...[
                  Icon(icone, size: 16),
                  const SizedBox(width: 6),
                  Text(rotulo),
                ],
              ]),
            ),
          ),
          if (tem && destino != null)
            Tooltip(
              message: caminho,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('para $nome',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _t.apagado, fontSize: 11)),
              ),
            ),
        ]);
      }),
    );
  }

  /// A Área de Trabalho e os Documentos do próprio técnico podem estar
  /// redirecionados para o OneDrive.
  String _pastaDoUsuario(_Lado l, String nome, [String? noOneDrive]) {
    final oneDrive = Platform.environment['OneDrive'];
    if (l.local && l.windows && oneDrive != null) {
      for (final n in [if (noOneDrive != null) noOneDrive, nome]) {
        final path = PathUtil.join(oneDrive, n, true);
        if (Directory(path).existsSync()) return path;
      }
    }
    return PathUtil.join(l.home, nome, l.windows);
  }

  List<PopupMenuEntry<VoidCallback>> _atalhos(
      BuildContext menu, _Lado l) {
    PopupMenuItem<VoidCallback> item(
            IconData icone, String rotulo, VoidCallback acao,
            {Widget? trailing}) =>
        PopupMenuItem(
          value: acao,
          height: 34,
          child: Row(children: [
            Icon(icone, size: 16, color: _t.destaque),
            const SizedBox(width: 10),
            Flexible(
                child: Text(rotulo,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: _t.texto, fontSize: 13))),
            if (trailing != null) trailing,
          ]),
        );
    PopupMenuItem<VoidCallback> ir(
            IconData icone, String rotulo, String path) =>
        item(icone, rotulo, () => _abrir(l, path));
    final home = l.home;
    final podeSalvar = l.pasta.isNotEmpty &&
        l.pasta != '/' &&
        !l.salvas.contains(l.pasta);
    return [
      if (home.isNotEmpty) ...[
        ir(Icons.desktop_windows_outlined, 'Área de Trabalho',
            _pastaDoUsuario(l, 'Desktop', 'Área de Trabalho')),
        ir(Icons.description_outlined, 'Documentos',
            _pastaDoUsuario(l, 'Documents', 'Documentos')),
        ir(Icons.download_outlined, 'Downloads',
            PathUtil.join(home, 'Downloads', l.windows)),
        ir(Icons.image_outlined, 'Imagens',
            PathUtil.join(home, 'Pictures', l.windows)),
        ir(Icons.person_outline, 'Pasta do usuário', home),
      ],
      if (l.windows)
        for (final u in l.unidades) ir(Icons.storage, 'Disco ($u)', '$u\\')
      else
        ir(Icons.storage, 'Raiz (/)', '/'),
      if (!l.local && l.windows && home.isNotEmpty) ...[
        const PopupMenuDivider(),
        ir(Icons.auto_delete_outlined, 'Temporários do usuário',
            PathUtil.join(home, r'AppData\Local\Temp', true)),
        ir(Icons.delete_sweep_outlined, 'Temporários do Windows',
            r'C:\Windows\Temp'),
        ir(Icons.apps, 'Arquivos de Programas', r'C:\Program Files'),
      ],
      if (l.salvas.isNotEmpty || podeSalvar) const PopupMenuDivider(),
      for (final s in l.salvas)
        item(Icons.bookmark, s, () => _abrir(l, s),
            trailing: IconButton(
              tooltip: 'Remover',
              icon: Icon(Icons.close, size: 14, color: _t.apagado),
              onPressed: () => Navigator.pop<VoidCallback>(
                  menu,
                  () => _gravarSalvas(
                      l, l.salvas.where((x) => x != s).toList())),
            )),
      if (podeSalvar)
        item(Icons.bookmark_add_outlined, 'Salvar esta pasta',
            () => _gravarSalvas(l, [...l.salvas, l.pasta])),
    ];
  }

  Widget _painel(_Lado l) {
    final nome = l.local ? 'Este computador' : widget.ffi.ffiModel.pi.hostname;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            l.filtroFoco.requestFocus,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            l.filtroFoco.requestFocus,
      },
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
          child: Row(children: [
            Icon(l.local ? Icons.laptop : Icons.desktop_windows,
                size: 18, color: _t.destaque),
            const SizedBox(width: 8),
            Expanded(
              child: Text(nome,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: _t.texto, fontWeight: FontWeight.w700)),
            ),
            PopupMenuButton<VoidCallback>(
              tooltip: 'Atalhos e pastas salvas',
              color: _t.painel,
              icon: Icon(Icons.star_border, size: 18, color: _t.texto),
              onSelected: (acao) => acao(),
              itemBuilder: (menu) => _atalhos(menu, l),
            ),
            _icone(
                l.ctrl.options.value.showHidden
                    ? Icons.visibility
                    : Icons.visibility_off,
                'Mostrar arquivos ocultos', () {
              l.ctrl.toggleShowHidden();
              setState(() {});
            }, ativo: l.ctrl.options.value.showHidden),
            _icone(Icons.refresh, 'Atualizar', l.ctrl.refresh),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(children: [
            _icone(Icons.arrow_back, 'Voltar', () => _voltar(l)),
            _icone(Icons.arrow_forward, 'Avançar',
                l.avancar.isEmpty ? null : () => _seguir(l)),
            _icone(Icons.arrow_upward, 'Pasta acima', () => _subir(l)),
            Expanded(child: SizedBox(height: 36, child: _trilha(l, nome))),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 6, 8),
          child: Row(children: [
            Expanded(child: SizedBox(height: 34, child: _campoFiltro(l))),
            const SizedBox(width: 6),
            _icone(Icons.create_new_folder_outlined, 'Nova pasta',
                () => _novaPasta(l)),
            Obx(() {
              final tem = SelectedItems.valid(l.sel.items);
              return Row(mainAxisSize: MainAxisSize.min, children: [
                _icone(
                    Icons.edit_outlined,
                    'Renomear',
                    tem && l.sel.items.length == 1
                        ? () => _renomear(l)
                        : null),
                _icone(Icons.delete_outline, 'Apagar',
                    tem ? () => _apagar(l) : null),
                _icone(Icons.copy, 'Copiar caminho',
                    tem ? () => _copiarCaminho(l) : null),
              ]);
            }),
          ]),
        ),
        Divider(height: 1, color: _t.linha),
        Expanded(child: _listagem(l)),
      ]),
    );
  }

  Widget _campoFiltro(_Lado l) {
    OutlineInputBorder borda(Color cor) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: cor));
    return TextField(
      controller: l.filtro,
      focusNode: l.filtroFoco,
      onChanged: (_) => setState(l.limparSelecao),
      style: TextStyle(color: _t.texto, fontSize: 13),
      decoration: InputDecoration(
        hintText: 'Filtrar nesta pasta…',
        hintStyle: TextStyle(color: _t.apagado, fontSize: 13),
        prefixIcon: Icon(Icons.search, size: 16, color: _t.apagado),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: borda(_t.linha),
        enabledBorder: borda(_t.linha),
        focusedBorder: borda(_t.destaque),
      ),
    );
  }

  Widget _trilha(_Lado l, String raiz) {
    if (l.editandoCaminho) {
      return Focus(
        onFocusChange: (foco) {
          if (!foco) setState(() => l.editandoCaminho = false);
        },
        child: TextField(
          controller: l.caminho,
          autofocus: true,
          style: TextStyle(color: _t.texto, fontSize: 13),
          decoration: const InputDecoration(
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(horizontal: 12)),
          onSubmitted: (v) {
            setState(() => l.editandoCaminho = false);
            if (v.trim().isNotEmpty) _abrir(l, v.trim());
          },
        ),
      );
    }
    final partes = l.pasta.isEmpty || l.pasta == '/'
        ? <String>[]
        : PathUtil.split(l.pasta, l.windows);
    var acumulado = '';
    final trilha = <Widget>[
      TextButton.icon(
        icon: Icon(Icons.folder, size: 16, color: _t.aviso),
        label: Text(raiz),
        onPressed: () => _abrir(l, '/'),
      ),
    ];
    for (final p in partes) {
      acumulado =
          acumulado.isEmpty ? p : PathUtil.join(acumulado, p, l.windows);
      final destino = acumulado;
      final rotulo = p.replaceAll('\\', '');
      if (rotulo.isEmpty || p == '/') continue;
      trilha.add(Icon(Icons.chevron_right, size: 14, color: _t.apagado));
      trilha.add(TextButton(
          onPressed: () => _abrir(l, destino), child: Text(rotulo)));
    }
    return InkWell(
      onTap: () => setState(() {
        l.caminho.text = l.pasta;
        l.editandoCaminho = true;
      }),
      // Caminho longo: a rolagem começa no fim, onde está a pasta aberta.
      child: Align(
        alignment: Alignment.centerLeft,
        child: SingleChildScrollView(
          reverse: true,
          scrollDirection: Axis.horizontal,
          child: Row(children: trilha),
        ),
      ),
    );
  }

  Widget _cabecalho(_Lado l, String rotulo, SortBy ordem,
      {double? largura,
      EdgeInsetsGeometry padding = EdgeInsets.zero,
      bool alinharDireita = false}) {
    final ativo = l.ctrl.sortBy.value == ordem;
    final w = InkWell(
      onTap: () {
        l.ctrl.changeSortStyle(ordem,
            ascending: ativo ? !l.ctrl.sortAscending : true);
        setState(() {});
      },
      child: Padding(
        padding: padding,
        child: Row(
            mainAxisAlignment: alinharDireita
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              Text(rotulo,
                  style: TextStyle(
                      color: _t.apagado,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
              if (ativo)
                Icon(
                    l.ctrl.sortAscending
                        ? Icons.arrow_upward
                        : Icons.arrow_downward,
                    size: 12,
                    color: _t.apagado),
            ]),
      ),
    );
    return largura == null
        ? Expanded(child: w)
        : SizedBox(width: largura, child: w);
  }

  String _data(Entry e) => e.isDrive || e.modifiedTime == 0
      ? '—'
      : e.lastModified().toString().substring(0, 16);

  IconData _iconeDe(Entry e) => e.isDrive
      ? Icons.storage
      : e.isDirectory
          ? Icons.folder
          : Icons.insert_drive_file_outlined;

  Widget _listagem(_Lado l) {
    final lista = _visiveis(l);
    final selecionaveis = lista.where((e) => !e.isDrive).toList();
    return LayoutBuilder(builder: (context, c) {
      final mostrarData = c.maxWidth >= 400;
      return Column(children: [
        SizedBox(
          height: 34,
          child: Row(children: [
            SizedBox(
              width: 44,
              child: Obx(() => Checkbox(
                    value: l.sel.items.length == selecionaveis.length &&
                        selecionaveis.isNotEmpty,
                    onChanged: (v) {
                      l.sel.clear();
                      if (v == true) {
                        for (final e in selecionaveis) {
                          l.sel.add(e);
                        }
                      }
                    },
                  )),
            ),
            _cabecalho(l, 'Nome', SortBy.name,
                padding: const EdgeInsets.only(left: 28)),
            if (mostrarData)
              _cabecalho(l, 'Modificado', SortBy.modified, largura: 120),
            _cabecalho(l, 'Tamanho', SortBy.size,
                largura: 90,
                padding: const EdgeInsets.only(right: 14),
                alinharDireita: true),
          ]),
        ),
        Divider(height: 1, color: _t.linha),
        Expanded(
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter): () {
                if (l.sel.items.length == 1 && l.sel.items.first.isDirectory) {
                  _abrir(l, l.sel.items.first.path);
                }
              },
              const SingleActivator(LogicalKeyboardKey.backspace): () =>
                  _voltar(l),
              const SingleActivator(LogicalKeyboardKey.f2): () => _renomear(l),
              const SingleActivator(LogicalKeyboardKey.delete): () =>
                  _apagar(l),
              const SingleActivator(LogicalKeyboardKey.keyA, control: true):
                  () => l.sel.selectAll(selecionaveis),
              const SingleActivator(LogicalKeyboardKey.keyA, meta: true): () =>
                  l.sel.selectAll(selecionaveis),
            },
            child: Focus(
              focusNode: l.listaFoco,
              autofocus: !l.local,
              child: lista.isEmpty
                  ? Center(
                      child: Text(
                          l.pasta.isEmpty
                              ? translate('Connecting...')
                              : 'Nada para mostrar',
                          style: TextStyle(color: _t.apagado)))
                  : ListView.builder(
                      itemCount: lista.length,
                      itemExtent: 36,
                      itemBuilder: (_, i) =>
                          _linha(l, lista[i], lista, mostrarData),
                    ),
            ),
          ),
        ),
        Divider(height: 1, color: _t.linha),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Obx(() => Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    '${lista.length} itens'
                    '${l.sel.items.isEmpty ? '' : ' · ${l.sel.items.length} selecionado(s)'}',
                    style: TextStyle(color: _t.apagado, fontSize: 12)),
              )),
        ),
      ]);
    });
  }

  Widget _linha(_Lado l, Entry e, List<Entry> lista, bool mostrarData) {
    final apagado = TextStyle(color: _t.apagado, fontSize: 12);
    return Obx(() {
      final marcado = l.sel.items.contains(e);
      return InkWell(
        onTap: () => _clicar(l, e, lista),
        child: Container(
          color: marcado ? _t.painel2 : null,
          child: Row(children: [
            SizedBox(
              width: 44,
              child: e.isDrive
                  ? null
                  : Checkbox(
                      value: marcado, onChanged: (_) => _alternar(l, e)),
            ),
            Expanded(
              child: Row(children: [
                Icon(_iconeDe(e),
                    size: 18, color: e.isFile ? _t.apagado : _t.aviso),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(e.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: _t.texto, fontSize: 13)),
                ),
              ]),
            ),
            if (mostrarData)
              SizedBox(width: 120, child: Text(_data(e), style: apagado)),
            SizedBox(
                width: 90,
                child: Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: Text(
                      e.isFile ? readableFileSize(e.size.toDouble()) : '—',
                      textAlign: TextAlign.right,
                      style: apagado),
                )),
          ]),
        ),
      );
    });
  }

  Widget _barraTransferencias() {
    return Obx(() {
      final jobs = _jobs.jobTable;
      final ativos = jobs.where((j) => j.state == JobState.inProgress).length;
      final resumo = jobs.isEmpty
          ? 'Nenhuma ainda — selecione itens e use Enviar ou Baixar'
          : '${jobs.length} no total · $ativos em andamento';
      return Column(mainAxisSize: MainAxisSize.min, children: [
        InkWell(
          onTap: () => setState(() => _transferencias = !_transferencias),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Icon(Icons.swap_vert, size: 18, color: _t.destaque),
              const SizedBox(width: 8),
              Text('Transferências',
                  style: TextStyle(
                      color: _t.texto, fontWeight: FontWeight.w700)),
              const SizedBox(width: 12),
              Expanded(
                  child: Text(resumo,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: _t.apagado, fontSize: 12))),
              Icon(_transferencias ? Icons.expand_more : Icons.expand_less,
                  color: _t.apagado),
            ]),
          ),
        ),
        if (_transferencias && jobs.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 170),
            child: ListView(
                shrinkWrap: true,
                children: [for (final j in jobs.toList()) _tarefa(j)]),
          ),
      ]);
    });
  }

  Widget _tarefa(JobProgress j) {
    return ListTile(
      dense: true,
      leading: Icon(
          j.type != JobType.transfer
              ? Icons.delete_outline
              : j.isRemoteToLocal
                  ? Icons.download
                  : Icons.upload,
          size: 18,
          color: j.state == JobState.error ? _t.perigo : _t.destaque),
      title: Text(j.jobName,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: _t.texto, fontSize: 12)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(j.getStatus(),
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: _t.apagado, fontSize: 11)),
        if (j.type == JobType.transfer && j.state == JobState.inProgress)
          LinearProgressIndicator(
              value: j.percent.clamp(0.0, 1.0).toDouble(),
              color: _t.destaque,
              backgroundColor: _t.linha),
      ]),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (j.state == JobState.paused)
          _icone(Icons.play_arrow, 'Retomar', () => _jobs.resumeJob(j.id)),
        _icone(Icons.close, 'Remover', () {
          _jobs.jobTable.remove(j);
          _jobs.cancelJob(j.id);
        }),
      ]),
    );
  }
}
