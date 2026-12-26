import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yt_extractor/yt_extractor.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LanAudioApp());
}

class Track {
  const Track({
    required this.id,
    required this.title,
    this.author = '',
    this.duration,
  });

  final String id;
  final String title;
  final String author;
  final Duration? duration;

  String get url => 'https://www.youtube.com/watch?v=$id';
}

class LanAudioApp extends StatelessWidget {
  const LanAudioApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'LAN Audio',
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF83E6CC),
            brightness: Brightness.dark,
          ),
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
  final extractor = YtExtractor(timeout: const Duration(minutes: 2));
  final player = AudioPlayer();
  final query = TextEditingController();
  final queue = <Track>[];
  final history = <Track>[];
  final results = <Track>[];
  final downloads = <String>[];

  Track? current;
  bool searching = false;
  bool resolving = false;
  bool downloading = false;
  bool shuffle = false;
  bool repeat = false;
  String status = 'Ищи музыку или вставь ссылку YouTube';
  int tab = 0;
  int generation = 0;
  StreamSubscription<PlayerState>? playerSub;

  @override
  void initState() {
    super.initState();
    playerSub = player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        _next();
      }
    });
    _loadHistory();
    _initializeExtractor();
  }

  Future<void> _initializeExtractor() async {
    try {
      await extractor.init();
      if (mounted) setState(() => status = 'YouTube готов к работе');
    } catch (e) {
      if (mounted) setState(() => status = 'Ошибка запуска YouTube-модуля: $e');
    }
  }

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final ids = prefs.getStringList('history') ?? const <String>[];
    if (ids.isEmpty) return;
    final restored = ids
        .map((id) => Track(id: id, title: 'YouTube • $id'))
        .toList();
    if (mounted) setState(() => history.addAll(restored));
  }

  @override
  void dispose() {
    playerSub?.cancel();
    player.dispose();
    query.dispose();
    super.dispose();
  }

  String? _extractVideoId(String input) {
    final value = input.trim();
    if (value.isEmpty) return null;

    final directId = RegExp(r'^[A-Za-z0-9_-]{11}$').firstMatch(value);
    if (directId != null) return directId.group(0);

    final uri = Uri.tryParse(
      value.startsWith('http://') || value.startsWith('https://')
          ? value
          : 'https://$value',
    );

    if (uri != null) {
      final host = uri.host.toLowerCase();
      if (host == 'youtu.be' || host.endsWith('.youtu.be')) {
        if (uri.pathSegments.isNotEmpty) {
          final candidate = uri.pathSegments.first;
          if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(candidate)) {
            return candidate;
          }
        }
      }

      if (host.contains('youtube.com') || host.contains('youtube-nocookie.com')) {
        final queryId = uri.queryParameters['v'];
        if (queryId != null &&
            RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(queryId)) {
          return queryId;
        }
        final segments = uri.pathSegments;
        if (segments.length >= 2 &&
            const {'shorts', 'live', 'embed', 'v'}.contains(segments.first) &&
            RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(segments[1])) {
          return segments[1];
        }
      }
    }

    // Also accept a pasted bare video ID followed by query parameters.
    final match = RegExp(r'([A-Za-z0-9_-]{11})').firstMatch(value);
    if (match != null &&
        (value.length == 11 ||
            value.startsWith(match.group(0)!) &&
                value.substring(11).startsWith('?'))) {
      return match.group(1);
    }
    return null;
  }

  Future<void> _search() async {
    final q = query.text.trim();
    if (q.isEmpty || searching) return;

    final requestId = ++generation;
    setState(() {
      searching = true;
      results.clear();
      status = 'Ищем на YouTube…';
    });

    try {
      final videoId = _extractVideoId(q);
      if (videoId != null) {
        final info = await extractor.getStreamInfo(
          'https://www.youtube.com/watch?v=$videoId',
        );
        final track = Track(
          id: videoId,
          title: info.name,
          author: info.uploaderName,
          duration: Duration(seconds: info.duration),
        );
        if (!mounted || requestId != generation) return;
        setState(() {
          results.add(track);
          status = 'Видео найдено';
        });
      } else {
        final page = await extractor.search(q, filter: SearchFilter.videos);
        final found = <Track>[];
        for (final item in page.items) {
          final itemUrl = item.url;
          final id = _extractVideoId(itemUrl);
          if (id == null) continue;
          found.add(Track(
            id: id,
            title: item.name,
            author: item.uploaderName,
          ));
        }
        if (!mounted || requestId != generation) return;
        setState(() {
          results.addAll(found);
          status = found.isEmpty
              ? 'Ничего не найдено. Попробуй изменить запрос.'
              : 'Найдено: ${found.length}';
        });
        await extractor.dispose(page.sessionId);
      }
    } catch (e) {
      if (mounted && requestId == generation) {
        setState(() => status = 'Ошибка поиска: ${_friendlyError(e)}');
      }
    } finally {
      if (mounted && requestId == generation) {
        setState(() => searching = false);
      }
    }
  }

  String _friendlyError(Object error) {
    final text = error.toString();
    if (text.contains('ReCaptcha') || text.contains('captcha')) {
      return 'YouTube временно запросил проверку. Подожди и попробуй позже.';
    }
    if (text.contains('429') || text.contains('RequestLimit')) {
      return 'YouTube ограничил частоту запросов. Подожди минуту.';
    }
    if (text.contains('NetworkException') ||
        text.contains('SocketException')) {
      return 'Нет соединения с YouTube. Проверь интернет и DNS.';
    }
    return text;
  }

  Future<String> _resolveAudioUrl(Track track) async {
    final info = await extractor.getStreamInfo(track.url);
    final audio = info.bestAudioStream;
    if (audio == null || audio.url.isEmpty) {
      throw Exception('YouTube не предоставил аудиопоток для этого видео.');
    }
    return audio.url;
  }

  Future<void> _play(Track track) async {
    final requestId = ++generation;
    setState(() {
      current = track;
      resolving = true;
      status = 'Получаем аудиопоток: ${track.title}';
    });

    try {
      // Resolve a fresh signed URL every time; YouTube stream URLs expire.
      final audioUrl = await _resolveAudioUrl(track);
      if (!mounted || requestId != generation) return;

      await player.setUrl(audioUrl);
      if (!mounted || requestId != generation) return;
      await player.play();

      final prefs = await SharedPreferences.getInstance();
      history.removeWhere((item) => item.id == track.id);
      history.insert(0, track);
      if (history.length > 100) history.removeLast();
      await prefs.setStringList(
        'history',
        history.map((item) => item.id).toList(),
      );

      if (mounted) setState(() => status = 'Сейчас играет: ${track.title}');
    } catch (e) {
      if (mounted && requestId == generation) {
        setState(() => status = 'Не удалось запустить: ${_friendlyError(e)}');
      }
    } finally {
      if (mounted && requestId == generation) {
        setState(() => resolving = false);
      }
    }
  }

  Future<void> _next() async {
    if (queue.isEmpty) {
      if (repeat && current != null) {
        await _play(current!);
      } else if (mounted) {
        setState(() => status = 'Очередь закончилась');
      }
      return;
    }
    final track = shuffle
        ? (queue..shuffle()).removeAt(0)
        : queue.removeAt(0);
    if (mounted) setState(() {});
    await _play(track);
  }

  Future<void> _download(Track track) async {
    if (downloading) return;
    setState(() {
      downloading = true;
      status = 'Загружаем: ${track.title}';
    });

    IOSink? sink;
    try {
      final audioUrl = await _resolveAudioUrl(track);
      final client = HttpClient();
      final request = await client.getUrl(Uri.parse(audioUrl));
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}');
      }

      final directory = await getApplicationDocumentsDirectory();
      final safeName = track.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final file = File('${directory.path}/${safeName}_${track.id}.audio');
      sink = file.openWrite();
      await response.pipe(sink);
      await sink.flush();
      await sink.close();
      sink = null;
      client.close();

      if (mounted) {
        setState(() {
          downloads.insert(0, file.path);
          status = 'Скачано: ${file.path}';
        });
      }
    } catch (e) {
      await sink?.close();
      if (mounted) {
        setState(() => status = 'Ошибка загрузки: ${_friendlyError(e)}');
      }
    } finally {
      if (mounted) setState(() => downloading = false);
    }
  }

  String _time(Duration? duration) {
    if (duration == null) return '--:--';
    final minutes = duration.inMinutes.toString();
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Widget _trackTile(Track track) => ListTile(
        leading: const CircleAvatar(
          backgroundColor: Color(0xFF242827),
          child: Icon(Icons.music_note, color: Color(0xFF83E6CC)),
        ),
        title: Text(track.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${track.author}  •  ${_time(track.duration)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: () => _play(track),
        trailing: PopupMenuButton<String>(
          onSelected: (value) {
            if (value == 'queue') setState(() => queue.add(track));
            if (value == 'download') _download(track);
            if (value == 'play') _play(track);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'play', child: Text('Играть сейчас')),
            PopupMenuItem(value: 'queue', child: Text('В очередь')),
            PopupMenuItem(value: 'download', child: Text('Скачать')),
          ],
        ),
      );

  Widget _searchPage() => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: query,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Трек, исполнитель или YouTube URL',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: searching ? null : _search,
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ),
          Expanded(
            child: searching
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    itemCount: results.length,
                    itemBuilder: (_, index) => _trackTile(results[index]),
                  ),
          ),
        ],
      );

  Widget _queuePage() => Column(
        children: [
          SwitchListTile(
            title: const Text('Перемешивание'),
            value: shuffle,
            onChanged: (value) => setState(() => shuffle = value),
          ),
          SwitchListTile(
            title: const Text('Повтор текущего трека'),
            value: repeat,
            onChanged: (value) => setState(() => repeat = value),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text('Очередь: ${queue.length}'),
                const Spacer(),
                TextButton(
                  onPressed: () => setState(queue.clear),
                  child: const Text('Очистить'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ReorderableListView.builder(
              itemCount: queue.length,
              onReorder: (oldIndex, newIndex) => setState(() {
                if (newIndex > oldIndex) newIndex--;
                queue.insert(newIndex, queue.removeAt(oldIndex));
              }),
              itemBuilder: (_, index) => ListTile(
                key: ValueKey('${queue[index].id}-$index'),
                leading: const Icon(Icons.drag_handle),
                title: Text(queue[index].title, maxLines: 1),
                onTap: () {
                  final track = queue.removeAt(index);
                  setState(() {});
                  _play(track);
                },
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => queue.removeAt(index)),
                ),
              ),
            ),
          ),
        ],
      );

  Widget _downloadsPage() => ListView(
        children: [
          if (downloads.isEmpty)
            const ListTile(title: Text('Загрузок пока нет')),
          for (final path in downloads)
            ListTile(
              leading: const Icon(Icons.download_done),
              title: Text(path.split('/').last, maxLines: 2),
              subtitle: Text(path),
            ),
        ],
      );

  Widget _historyPage() => ListView(
        children: [
          for (final track in history) _trackTile(track),
        ],
      );

  Widget _playerPanel() => Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: const BoxDecoration(
          color: Color(0xFF1B2220),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              current?.title ?? 'LAN Audio',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            StreamBuilder<Duration>(
              stream: player.positionStream,
              builder: (_, positionSnapshot) => StreamBuilder<Duration?>(
                stream: player.durationStream,
                builder: (_, durationSnapshot) {
                  final position = positionSnapshot.data ?? Duration.zero;
                  final duration = durationSnapshot.data ?? Duration.zero;
                  final max = duration.inMilliseconds.toDouble();
                  return Row(
                    children: [
                      Text(_time(position),
                          style: const TextStyle(fontSize: 11)),
                      Expanded(
                        child: Slider(
                          value: position.inMilliseconds
                              .toDouble()
                              .clamp(0, max > 0 ? max : 1)
                              .toDouble(),
                          max: max > 0 ? max : 1,
                          onChanged: max <= 0
                              ? null
                              : (value) => player.seek(
                                    Duration(milliseconds: value.toInt()),
                                  ),
                        ),
                      ),
                      Text(_time(duration),
                          style: const TextStyle(fontSize: 11)),
                    ],
                  );
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  onPressed: () => setState(() => shuffle = !shuffle),
                  icon: Icon(
                    Icons.shuffle,
                    color: shuffle ? const Color(0xFF83E6CC) : null,
                  ),
                ),
                IconButton(
                  onPressed: () => player.seek(Duration.zero),
                  icon: const Icon(Icons.skip_previous),
                ),
                StreamBuilder<PlayerState>(
                  stream: player.playerStateStream,
                  builder: (_, snapshot) {
                    final playing = snapshot.data?.playing ?? false;
                    return IconButton.filled(
                      onPressed: resolving
                          ? null
                          : () {
                              if (playing) {
                                player.pause();
                              } else if (current != null) {
                                player.play();
                              }
                            },
                      icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                      iconSize: 30,
                    );
                  },
                ),
                IconButton(
                  onPressed: _next,
                  icon: const Icon(Icons.skip_next),
                ),
                IconButton(
                  onPressed: () => setState(() => repeat = !repeat),
                  icon: Icon(
                    Icons.repeat,
                    color: repeat ? const Color(0xFF83E6CC) : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('LAN Audio'),
          actions: [
            IconButton(
              tooltip: 'История',
              onPressed: () => setState(() => tab = 3),
              icon: const Icon(Icons.history),
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: switch (tab) {
                0 => _searchPage(),
                1 => _queuePage(),
                2 => _downloadsPage(),
                _ => _historyPage(),
              },
            ),
            if (status.isNotEmpty)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                child: Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                ),
              ),
            if (resolving || downloading) const LinearProgressIndicator(),
            _playerPanel(),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab > 2 ? 0 : tab,
          onDestinationSelected: (index) => setState(() => tab = index),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.search),
              label: 'Поиск',
            ),
            NavigationDestination(
              icon: Icon(Icons.queue_music),
              label: 'Очередь',
            ),
            NavigationDestination(
              icon: Icon(Icons.download),
              label: 'Загрузки',
            ),
          ],
        ),
      );
}
