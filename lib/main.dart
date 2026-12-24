import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LanAudioApp());
}

class Track {
  const Track({required this.id, required this.title, this.author = '', this.duration});
  final String id, title, author;
  final Duration? duration;
}

class LanAudioApp extends StatelessWidget {
  const LanAudioApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'LAN Audio',
    theme: ThemeData(
      useMaterial3: true, brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF83E6CC), brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xFF101112),
      appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF101112)),
    ),
    home: const HomePage(),
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final yt = YoutubeExplode();
  final player = AudioPlayer();
  final query = TextEditingController();
  final queue = <Track>[];
  final history = <String>[];
  final results = <Track>[];
  final downloads = <String>[];
  Track? current;
  bool searching = false, resolving = false, downloading = false, shuffle = false, repeat = false;
  String status = 'Ищи музыку или вставь ссылку YouTube';
  int tab = 0, generation = 0;
  StreamSubscription<PlayerState>? playerSub;

  @override
  void initState() {
    super.initState();
    playerSub = player.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed) _next();
    });
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => history.addAll(p.getStringList('history') ?? const []));
  }

  @override
  void dispose() {
    playerSub?.cancel();
    player.dispose();
    yt.close();
    query.dispose();
    super.dispose();
  }

  String _idFromInput(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return value.trim();
    if (uri.host.contains('youtu.be')) return uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
    if (uri.host.contains('youtube.com') || uri.host.contains('youtube-nocookie.com')) {
      return uri.queryParameters['v'] ?? (uri.pathSegments.length > 1 && uri.pathSegments.first == 'shorts' ? uri.pathSegments[1] : '');
    }
    return value.trim();
  }

  Future<void> _search() async {
    final q = query.text.trim();
    if (q.isEmpty || searching) return;
    final gen = ++generation;
    setState(() { searching = true; results.clear(); status = 'Ищем на YouTube…'; });
    try {
      final id = _idFromInput(q);
      final List<Track> found = [];
      if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
        final v = await yt.videos.get(id);
        found.add(Track(id: v.id.value, title: v.title, author: v.author, duration: v.duration));
      } else {
        final items = await yt.search.search(q);
        for (final v in items.take(30)) {
          found.add(Track(id: v.id.value, title: v.title, author: v.author, duration: v.duration));
        }
      }
      if (!mounted || gen != generation) return;
      setState(() { results.addAll(found); status = 'Найдено: ${found.length}'; });
    } catch (e) {
      if (mounted && gen == generation) setState(() => status = 'Ошибка поиска: $e');
    } finally {
      if (mounted && gen == generation) setState(() => searching = false);
    }
  }

  Future<Uri> _resolve(String id) async {
    final manifest = await yt.videos.streamsClient.getManifest(id);
    final audio = manifest.audioOnly;
    if (audio.isEmpty) throw Exception('YouTube не вернул аудиопотоки');
    final stream = audio.withHighestBitrate();
    return stream.url;
  }

  Future<void> _play(Track track) async {
    final gen = ++generation;
    setState(() { current = track; resolving = true; status = 'Получаем аудиопоток…'; });
    try {
      final uri = await _resolve(track.id);
      if (!mounted || gen != generation) return;
      await player.setUrl(uri.toString());
      if (!mounted || gen != generation) return;
      unawaited(player.play());
      final p = await SharedPreferences.getInstance();
      history.remove(track.id); history.insert(0, track.id);
      if (history.length > 100) history.removeLast();
      await p.setStringList('history', history);
      setState(() => status = 'Сейчас играет: ${track.title}');
    } catch (e) {
      if (mounted && gen == generation) setState(() => status = 'Не удалось запустить: $e');
    } finally {
      if (mounted && gen == generation) setState(() => resolving = false);
    }
  }

  Future<void> _next() async {
    if (queue.isEmpty) {
      if (repeat && current != null) { await _play(current!); return; }
      if (mounted) setState(() => status = 'Очередь закончилась');
      return;
    }
    final t = shuffle ? (queue..shuffle()).removeAt(0) : queue.removeAt(0);
    if (mounted) setState(() {});
    await _play(t);
  }

  Future<void> _download(Track t) async {
    if (downloading) return;
    setState(() { downloading = true; status = 'Загружаем: ${t.title}'; });
    try {
      final manifest = await yt.videos.streamsClient.getManifest(t.id);
      final streamInfo = manifest.audioOnly.withHighestBitrate();
      final stream = yt.videos.streamsClient.get(streamInfo);
      final dir = await getApplicationDocumentsDirectory();
      final safe = t.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final file = File('${dir.path}/${safe}_${t.id}.webm');
      final sink = file.openWrite();
      await stream.pipe(sink);
      if (mounted) setState(() { downloads.insert(0, file.path); status = 'Скачано: ${file.path}'; });
    } catch (e) {
      if (mounted) setState(() => status = 'Ошибка загрузки: $e');
    } finally {
      if (mounted) setState(() => downloading = false);
    }
  }

  String _time(Duration? d) {
    if (d == null) return '--:--';
    final m = d.inMinutes.toString();
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Widget _trackTile(Track t, {bool canDownload = true}) => ListTile(
    leading: const CircleAvatar(backgroundColor: Color(0xFF242827), child: Icon(Icons.music_note, color: Color(0xFF83E6CC))),
    title: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: Text('${t.author}  •  ${_time(t.duration)}', maxLines: 1, overflow: TextOverflow.ellipsis),
    onTap: () => _play(t),
    trailing: PopupMenuButton<String>(
      onSelected: (v) { if (v == 'queue') setState(() => queue.add(t)); if (v == 'download') _download(t); if (v == 'play') _play(t); },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'play', child: Text('Играть сейчас')),
        PopupMenuItem(value: 'queue', child: Text('В очередь')),
        PopupMenuItem(value: 'download', child: Text('Скачать')),
      ],
    ),
  );

  Widget _searchPage() => Column(children: [
    Padding(padding: const EdgeInsets.all(12), child: Row(children: [
      Expanded(child: TextField(controller: query, textInputAction: TextInputAction.search, onSubmitted: (_) => _search(),
        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Трек, исполнитель или YouTube URL', border: OutlineInputBorder()))),
      const SizedBox(width: 8),
      IconButton.filled(onPressed: searching ? null : _search, icon: const Icon(Icons.search)),
    ])),
    Expanded(child: searching ? const Center(child: CircularProgressIndicator()) :
      ListView.builder(itemCount: results.length, itemBuilder: (_, i) => _trackTile(results[i]))),
  ]);

  Widget _queuePage() => Column(children: [
    SwitchListTile(title: const Text('Перемешивание'), value: shuffle, onChanged: (v) => setState(() => shuffle = v)),
    SwitchListTile(title: const Text('Повтор текущего трека'), value: repeat, onChanged: (v) => setState(() => repeat = v)),
    Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [
      Text('Очередь: ${queue.length}'), const Spacer(),
      TextButton(onPressed: () => setState(queue.clear), child: const Text('Очистить')),
    ])),
    Expanded(child: ReorderableListView.builder(itemCount: queue.length,
      onReorder: (a,b) => setState(() { if (b > a) b--; queue.insert(b, queue.removeAt(a)); }),
      itemBuilder: (_, i) => ListTile(key: ValueKey('${queue[i].id}-$i'), leading: const Icon(Icons.drag_handle),
        title: Text(queue[i].title, maxLines: 1), onTap: () { final t = queue.removeAt(i); setState(() {}); _play(t); },
        trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => queue.removeAt(i)))))),
  ]);

  Widget _downloadsPage() => ListView(children: [
    if (downloads.isEmpty) const ListTile(title: Text('Загрузок пока нет')),
    for (final path in downloads) ListTile(leading: const Icon(Icons.download_done), title: Text(path.split('/').last, maxLines: 2), subtitle: Text(path)),
  ]);

  Widget _playerPanel() => Container(
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
    decoration: const BoxDecoration(color: Color(0xFF1B2220), borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(current?.title ?? 'LAN Audio', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      StreamBuilder<Duration>(stream: player.positionStream, builder: (_, ps) =>
        StreamBuilder<Duration?>(stream: player.durationStream, builder: (_, ds) {
          final pos = ps.data ?? Duration.zero, dur = ds.data ?? Duration.zero;
          final max = dur.inMilliseconds.toDouble();
          return Row(children: [
            Text(_time(pos), style: const TextStyle(fontSize: 11)),
            Expanded(child: Slider(value: pos.inMilliseconds.toDouble().clamp(0, max > 0 ? max : 1).toDouble(),
              max: max > 0 ? max : 1, onChanged: max <= 0 ? null : (v) => player.seek(Duration(milliseconds: v.toInt())))),
            Text(_time(dur), style: const TextStyle(fontSize: 11)),
          ]);
        })),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconButton(onPressed: () => setState(() => shuffle = !shuffle), icon: Icon(Icons.shuffle, color: shuffle ? const Color(0xFF83E6CC) : null)),
        IconButton(onPressed: () => player.seek(Duration.zero), icon: const Icon(Icons.skip_previous)),
        StreamBuilder<PlayerState>(stream: player.playerStateStream, builder: (_, s) {
          final playing = s.data?.playing ?? false;
          return IconButton.filled(onPressed: resolving ? null : () { if (playing) { player.pause(); } else if (current != null) { player.play(); } },
            icon: Icon(playing ? Icons.pause : Icons.play_arrow), iconSize: 30);
        }),
        IconButton(onPressed: _next, icon: const Icon(Icons.skip_next)),
        IconButton(onPressed: () => setState(() => repeat = !repeat), icon: Icon(Icons.repeat, color: repeat ? const Color(0xFF83E6CC) : null)),
      ]),
    ]),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('LAN Audio'), actions: [
      IconButton(tooltip: 'История', onPressed: () => setState(() => tab = 3), icon: const Icon(Icons.history)),
    ]),
    body: Column(children: [
      Expanded(child: switch (tab) { 0 => _searchPage(), 1 => _queuePage(), 2 => _downloadsPage(), _ => ListView(children: [
        for (final id in history) ListTile(leading: const Icon(Icons.history), title: Text('YouTube • $id'),
          onTap: () async { try { final v = await yt.videos.get(id); _play(Track(id: id, title: v.title, author: v.author, duration: v.duration)); } catch (_) {} }),
      ]) }),
      if (status.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Text(status, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.secondary))),
      if (resolving || downloading) const LinearProgressIndicator(),
      _playerPanel(),
    ]),
    bottomNavigationBar: NavigationBar(selectedIndex: tab > 2 ? 0 : tab, onDestinationSelected: (i) => setState(() => tab = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.search), label: 'Поиск'),
        NavigationDestination(icon: Icon(Icons.queue_music), label: 'Очередь'),
        NavigationDestination(icon: Icon(Icons.download), label: 'Загрузки'),
      ]),
  );
}
