// "Inspect for Instagram" for Claude: inspect_for_instagram (where a long
// video can be cut into parts without cutting into talking - the same
// planners as the app, core/publish/parts.dart, on the sound pictures of
// the files) and export_parts (the parts as numbered files, ONE
// background job in the kit job store: get_export_status and
// cancel_export cover it). Neither changes the project. Part of
// tools.dart.
part of 'tools.dart';

extension _PartsTools on ClipForgeTools {
  List<ToolDef> get _partsToolDefs => [
        ToolDef(
          name: 'inspect_for_instagram',
          title: 'Where a long video can be cut into parts',
          description:
              'For sharing a long video on Instagram, Facebook or WhatsApp '
              'status in parts: listens to the timeline as it is cut now '
              '(the sound pictures of its files; no AI, loudness only) and '
              'proposes where it is safe to cut, so that no part starts or '
              'ends in the middle of talking. A cut goes in the middle of '
              'a pause. Up to three proposals: "one_minute" (recommended: '
              'about equal parts, each under 60 s), "natural" (cuts at the '
              'longest pauses, lengths differ, no part over 60 s) and '
              '"longer" (each under 3 minutes, for Reels); only the ones '
              'that make sense are returned, and a video under a minute '
              '"fits in one part". Every cut has a confidence: "clear" '
              '(a clear pause), "weak" (a short pause, or one that hardly '
              'stands out - music inside the recording) or "none" (no '
              'pause near: the quietest moment; it may land in a word). '
              'Music on its own sound row is left out of the listening. '
              'Changes nothing. Tell the user the number and lengths of '
              'the parts and which cuts are not clear, then make the files '
              'with export_parts.',
          properties: {
            'project_id': _projectId,
            'from_ms': _int('Inspect only from this time of the timeline, '
                'in ms.', min: 0),
            'to_ms': _int('Inspect only up to this time, in ms.', min: 0),
          },
          required: const ['project_id'],
          readOnly: true,
          idempotent: true,
          openWorld: true,
          handler: _inspectForInstagram,
        ),
        ToolDef(
          name: 'export_parts',
          title: 'Export a video in numbered parts',
          description:
              'Exports the parts of inspect_for_instagram as numbered '
              'files, "<Project>, part 1 of 4.mp4" and so on, as ONE '
              'background job (like export_kit: it waits up to '
              'wait_seconds, then answers with a job_id; follow it with '
              'get_export_status, stop it with cancel_export). The project '
              'is NOT changed: each part is a range of its timeline; '
              'titles and captions inside a part are kept, one that runs '
              'over a cut is in both parts. Give proposal ("one_minute", '
              '"natural", "longer") to use the cuts the inspection '
              'proposes now, or cuts with your own cut times (e.g. the '
              'proposed ones with one moved). shape "keep" keeps the '
              'video\'s shape, "upright" makes 9:16 with blurred sides '
              '(default for "longer"); size "full" is 1080p (Instagram, '
              'Facebook), "small" a small file for WhatsApp. Existing '
              'files are never overwritten: a second set becomes '
              '"<Project> (2), part 1 of 4.mp4". Warnings name parts that '
              'are over the limit and cuts that are not in a clear pause. '
              'ClipForge never uploads: tell the user where the folder is '
              'and to post the parts in their order.',
          properties: {
            'project_id': _projectId,
            'proposal': _str('Which proposal of inspect_for_instagram. '
                'Default "one_minute".',
                values: const ['one_minute', 'natural', 'longer']),
            'cuts': {
              'type': 'array',
              'items': {'type': 'integer', 'minimum': 0},
              'description': 'Your own cut times on the timeline, each in ms '
                  '(used instead of proposal). Rounded to 0.1 s.',
            },
            'from_ms': _int('Only this stretch of the timeline: its start, '
                'in ms.', min: 0),
            'to_ms': _int('Only this stretch: its end, in ms.', min: 0),
            'shape': _str('"keep" (the video\'s shape) or "upright" (9:16, '
                'blurred sides). Default "keep"; "upright" for the '
                '"longer" proposal.', values: const ['keep', 'upright']),
            'size': _str('"full" (1080p) or "small" (a small file for '
                'WhatsApp). Default "full".', values: const ['full', 'small']),
            'output_dir': _str('The folder for the parts. Default: '
                '"exports/<Project> parts" next to the projects.'),
            'hardware': _bool('Use the graphics card when there is one. '
                'Default true.'),
            'wait_seconds': _int('How long to wait for the result before '
                'answering with the job_id (default $kDefaultExportWait).',
                min: 0, max: kMaxStatusWait),
          },
          required: const ['project_id'],
          openWorld: true,
          handler: _exportParts,
        ),
      ];

  /// Listens to [project]'s timeline; [warnings] gets what could not be
  /// listened to.
  Future<TimelineSound> _timelineSound(
      Project project, List<String> warnings) async {
    final wanted = timelineSoundsOf(project);
    final engine = await media.requireEngine();
    try {
      await evictSoundPeaks(_peaksDir);
    } catch (_) {}
    for (final w in wanted) {
      if (!File(w.path).existsSync()) {
        warnings.add('"${p.basename(w.path)}" is missing: its sound was not '
            'listened to (relink_media).');
      }
    }
    return listenToTimeline(project, engine, cacheDir: _peaksDir);
  }

  ({int? from, int? to}) _partsRange(Map<String, dynamic> a, Project project) {
    final from = ClipForgeTools._i(a, 'from_ms'),
        to = ClipForgeTools._i(a, 'to_ms');
    if (from != null && to != null && to <= from) {
      throw ToolError('to_ms ($to) must be after from_ms ($from).');
    }
    if (from != null && from >= project.durationMs) {
      throw ToolError('from_ms ($from) is past the end of the video '
          '(${project.durationMs} ms).');
    }
    return (from: from, to: to);
  }

  static String _confidenceWords(PartCut c) => switch (c.confidence) {
        CutConfidence.clear =>
          'clear pause${c.pause == null ? '' : ' of ${c.pause!.lengthMs} ms'}',
        CutConfidence.weak =>
          'weak pause${c.pause == null ? '' : ' of ${c.pause!.lengthMs} ms'}',
        CutConfidence.none => 'NO pause found, cut at the quietest moment',
      };

  Map<String, dynamic> _proposalJson(PartsProposal x) {
    final b = x.bounds;
    return {
      'proposal': partsKindId(x.kind),
      'label': partsKindLabel(x.kind),
      'partCount': x.count,
      'limitMs': x.limitMs,
      'cuts': [for (final c in x.cuts) c.toJson()],
      'cutsMs': [for (final c in x.cuts) c.ms],
      'parts': [
        for (var i = 0; i < x.count; i++)
          {
            'part': i + 1,
            'fromMs': b[i],
            'toMs': b[i + 1],
            'lengthMs': b[i + 1] - b[i],
            'note': ?x.partNote(i),
          },
      ],
      'unsureCuts': x.unsureCuts,
    };
  }

  Future<ToolResult> _inspectForInstagram(
      Map<String, dynamic> a, ToolCall call) async {
    final project = (await _load(a['project_id'])).project;
    if (project.clips.isEmpty) {
      throw ToolError('The project "${project.name}" has no clips, so '
          'there is nothing to inspect.');
    }
    final r = _partsRange(a, project);
    final warnings = <String>[];
    final sound = await _timelineSound(project, warnings);
    final found = inspectParts(sound, fromMs: r.from, toMs: r.to);
    if (!sound.heard) {
      warnings.add('The sound could not be listened to: the cuts are at '
          'equal distances and none is sure.');
    }
    final text = StringBuffer();
    final whole = found.fromMs == 0 && found.toMs == project.durationMs;
    final what = whole
        ? '"${project.name}"'
        : '${_mss(found.fromMs)}-${_mss(found.toMs)} of "${project.name}"';
    if (found.fitsInOne) {
      text.writeln('$what is ${partLength(found.lengthMs)} long: it already '
          'fits in one part (under a minute). Export it as it is: '
          'export_kit with "instagram" or "whatsapp", or export_video.');
    } else {
      text.writeln('$what is ${partLength(found.lengthMs)} long; '
          '${sound.pauses.length} pause(s) were found '
          '(${sound.pauses.where((x) => x.clear).length} clear). '
          'Times are ms on the timeline, then [m:ss.t].');
      for (final (i, x) in found.proposals.indexed) {
        text.writeln('\n${partsKindId(x.kind)}'
            '${i == 0 ? ' (recommended)' : ''} - '
            '${partsKindLabel(x.kind)}: ${x.count} parts of '
            '${x.lengths.map(partLength).join(', ')}'
            '${x.unsureCuts == 0 ? '' : '; ${x.unsureCuts} of ${x.cuts.length} cut(s) not in a clear pause'}');
        for (final (n, c) in x.cuts.indexed) {
          text.writeln('  cut ${n + 1}: ${c.ms} [${formatCutTime(c.ms)}] '
              '${_confidenceWords(c)}');
        }
        for (var n = 0; n < x.count; n++) {
          final note = x.partNote(n);
          if (note != null) text.writeln('  part ${n + 1}: $note');
        }
      }
      text.writeln('\nNothing was changed. Make the files with export_parts '
          '(proposal, or cuts with your own times).');
    }
    for (final w in warnings) {
      text.writeln('Warning: $w');
    }
    return ToolResult(text.toString().trimRight(), structured: {
      'projectId': project.id,
      'durationMs': project.durationMs,
      'fromMs': found.fromMs,
      'toMs': found.toMs,
      'fitsInOne': found.fitsInOne,
      'listened': sound.heard,
      'pauses': sound.pauses.length,
      'clearPauses': sound.pauses.where((x) => x.clear).length,
      if (found.proposals.isNotEmpty)
        'recommended': partsKindId(found.proposals.first.kind),
      'proposals': [for (final x in found.proposals) _proposalJson(x)],
      if (warnings.isNotEmpty) 'warnings': warnings,
    });
  }

  Future<ToolResult> _exportParts(Map<String, dynamic> a, ToolCall call) async {
    final project = (await _load(a['project_id'])).project;
    if (project.clips.isEmpty) {
      throw ToolError('The project "${project.name}" has no clips, so '
          'there is nothing to export.');
    }
    final missing = <String>{
      for (final c in project.clips)
        if (!File(c.path).existsSync()) c.path,
      for (final x in project.audio)
        if (!File(x.path).existsSync()) x.path,
      for (final o in project.overlays)
        if (!File(o.path).existsSync()) o.path,
    };
    if (missing.isNotEmpty) {
      throw ToolError('Cannot export "${project.name}": '
          '${missing.length} media file(s) are missing: '
          '${missing.join('; ')}');
    }
    final r = _partsRange(a, project);
    final warnings = <String>[];
    final sound = await _timelineSound(project, warnings);
    final found = inspectParts(sound, fromMs: r.from, toMs: r.to);
    final PartsProposal proposal;
    final rawCuts = a['cuts'];
    if (rawCuts is List) {
      final times = <int>[];
      for (final x in rawCuts) {
        if (x is! num) throw ToolError('cuts must be whole numbers (ms).');
        if (x <= found.fromMs || x >= found.toMs) {
          throw ToolError('The cut at ${x.toInt()} ms is not inside the '
              'video (${found.fromMs}-${found.toMs} ms).');
        }
        times.add(x.toInt());
      }
      final wanted = a['proposal'] == 'longer';
      proposal = PartsDraft.fromTimes(sound, times,
              fromMs: found.fromMs,
              toMs: found.toMs,
              limitMs: wanted ? kLongPartLimitMs : kPartLimitMs)
          .proposal;
    } else {
      final want = (a['proposal'] as String?) ?? 'one_minute';
      if (found.fitsInOne) {
        throw ToolError('This video is ${partLength(found.lengthMs)} long: '
            'it already fits in one part. Export it as it is with '
            'export_kit ("instagram" or "whatsapp") or export_video.');
      }
      final match = found.proposals
          .where((x) => partsKindId(x.kind) == want)
          .firstOrNull;
      if (match == null) {
        throw ToolError('There is no "$want" proposal for this video '
            '(offered: ${found.proposals.map((x) => partsKindId(x.kind)).join(', ')}): '
            '${want == 'longer' ? 'it is not longer than 3 minutes' : 'the natural breaks are the same as the one-minute parts'}. '
            'Call inspect_for_instagram to see them.');
      }
      proposal = match;
    }
    final shape = switch (a['shape']) {
      'upright' => PartsShape.upright,
      'keep' => PartsShape.keep,
      _ => suggestedPartsShape(project, proposal.kind),
    };
    final size = a['size'] == 'small' ? PartsSize.small : PartsSize.full;
    final hardware = a['hardware'] != false;
    var folder = a['output_dir'] == null
        ? p.join(p.dirname(store.rootPath), 'exports',
            '${kitSafeName(project.name)} parts')
        : ClipForgeTools._path(a['output_dir'], 'output_dir');
    if (FileSystemEntity.typeSync(folder) == FileSystemEntityType.file) {
      throw ToolError('output_dir "$folder" is a file; give a folder.');
    }
    folder = p.normalize(folder);
    final all = jobs.list();
    for (final j in all) {
      if (j.isActive && p.equals(j.outputPath, folder)) {
        final v = await viewJob(j);
        if (v.status != kJobLost) {
          throw ToolError('Files are already being exported into "$folder" '
              '(job_id ${j.id}). Follow it with get_export_status.');
        }
      }
    }
    final names = freePartFileNames(folder, project.name, proposal.count);
    final KitPlan plan;
    try {
      plan = await planParts(project, proposal.bounds,
          shape: shape,
          size: size,
          fileNames: names,
          useHardwareEncoder: hardware);
    } on ExportException catch (e) {
      throw ToolError(e.message);
    }
    String? ffmpegPath, ffprobePath;
    if (exportLauncher.needsFfmpeg) {
      final engine = await media.requireEngine();
      ffmpegPath = engine.ffmpegPath;
      ffprobePath = engine.ffprobePath;
    }
    final needsFonts = plan.items
        .any((i) => i.project.titles.any((t) => t.text.trim().isNotEmpty));
    if (needsFonts && media.fonts == null) {
      throw ToolError('This project has titles or captions, but the font '
          'files were not found (looked in: ${fontsChecked.join('; ')}).');
    }
    final speeds = <String, double>{
      for (final kind in const ['sound', 'video-gpu', 'video-cpu'])
        if (rememberedSpeed(all, kind, host: localHostName()) != null)
          kind: rememberedSpeed(all, kind, host: localHostName())!,
    };
    var estimate = 0, low = 0, high = 0;
    final listed = <String>[];
    final lengths = proposal.lengths;
    for (final (i, item) in plan.items.indexed) {
      final e = estimateRenderMs(item.project, item.options, speeds: speeds);
      estimate += e.ms;
      low += e.lowMs;
      high += e.highMs;
      final canvas = item.project.canvasSize;
      listed.add('${item.fileName} (${partLength(lengths[i])}, '
          '${canvas.width}x${canvas.height}'
          '${item.reshaped ? ', upright with blurred sides' : ''})');
      final note = proposal.partNote(i);
      if (note != null) warnings.add('Part ${i + 1}: $note');
    }
    for (final (i, c) in proposal.cuts.indexed) {
      if (c.confidence == CutConfidence.weak) {
        warnings.add('Cut ${i + 1} at ${c.ms} ms is in a weak pause: it may '
            'clip a word.');
      } else if (c.confidence == CutConfidence.none && c.moved) {
        warnings.add('Cut ${i + 1} at ${c.ms} ms is not in a pause.');
      }
    }
    final id = _newId().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final record = ExportJobRecord(
      id: id,
      projectId: project.id,
      projectName: project.name,
      outputPath: folder,
      partPath: folder,
      format: kKitFormat,
      quality: partsSizeId(size),
      fps: 30,
      hardware: hardware,
      overwrite: false,
      createdAt: DateTime.now(),
      projectDurationMs: proposal.toMs - proposal.fromMs,
      estimateMs: estimate,
      estimateBasis: 'between ${durationText(low)} and ${durationText(high)} '
          'for all ${listed.length} part(s)',
      heartbeatAt: DateTime.now(),
      host: localHostName(),
      runner: exportLauncher.description,
      ffmpegPath: ffmpegPath,
      ffprobePath: ffprobePath,
      fontsDir: media.fonts == null ? null : p.dirname(media.fonts!.regular),
      notes: warnings,
      details: {
        'kit': true,
        'parts': true,
        'planned': listed,
        'proposal': partsKindId(proposal.kind),
        'cutsMs': [for (final c in proposal.cuts) c.ms],
        'shape': partsShapeId(shape),
        'size': partsSizeId(size),
      },
    );
    return _startKitJob(
        record,
        {
          'split': PartsJobPlan(project, proposal.bounds, names,
                  shape: shape, size: size)
              .toJson(),
        },
        a,
        call);
  }

  /// The answer about an export_parts job (get_export_status covers it).
  ToolResult _partsResult(JobView v, List<Map<String, dynamic>> files,
      List<String> planned, String notes,
      {bool started = false}) {
    final r = v.record;
    final percent = (r.progress * 100).floor();
    String fileLine(Map<String, dynamic> f) {
      final size =
          ((f['sizeBytes'] as int? ?? 0) / (1024 * 1024)).toStringAsFixed(1);
      final len = f['durationMs'] as int?;
      final wide = (f['width'] as int?) ?? 0;
      return '- ${p.basename('${f['path']}')}: $size MB'
          '${len == null ? '' : ', ${partLength(len)}'}'
          '${wide > 0 ? ', ${f['width']}x${f['height']}' : ''}';
    }

    final String text;
    switch (v.status) {
      case kJobFinished:
        text = 'The ${files.length} part(s) are ready in:\n${r.outputPath}\n'
            '${files.map(fileLine).join('\n')}\n'
            'Took ${durationText(v.elapsedMs)} (job_id ${r.id}).$notes\n'
            'The project was not changed. Tell the user where the folder '
            'is and to post the parts in their order: Instagram and '
            'Facebook take one video at a time (ClipForge does not post).';
      case kJobFailed:
        text = 'Making the parts failed (job_id ${r.id}): '
            '${r.error ?? 'unknown error'}.'
            '${files.isEmpty ? '' : '\nFinished before that, and kept:\n${files.map(fileLine).join('\n')}'}'
            '${(r.log ?? '').isEmpty ? '' : '\nLast lines of the FFmpeg log:\n${r.log}'}';
      case kJobCancelled:
        text = 'Making the parts was cancelled (job_id ${r.id}).'
            '${files.isEmpty ? ' No file was written.' : ' Finished before that, and kept in ${r.outputPath}:\n${files.map(fileLine).join('\n')}'}';
      case kJobLost:
        text = 'Making the parts (job_id ${r.id}) stopped without '
            'finishing: its process is gone (it last reported '
            '${durationText(v.quietForMs)} ago at $percent%). Parts that '
            'were complete are in ${r.outputPath}. Start it again with '
            'export_parts (a new set of files is made; nothing is '
            'overwritten).';
      default:
        final eta =
            v.etaMs == null ? '' : ', about ${durationText(v.etaMs!)} left';
        text = '${started ? 'Making the parts has started' : 'Making the parts is ${v.status}'} '
            '(job_id ${r.id}): $percent% of ${planned.length} part(s) after '
            '${durationText(v.elapsedMs)}$eta'
            '${started ? ' (first estimate: about ${durationText(r.estimateMs)}, ${r.estimateBasis})' : ''}. '
            'Call get_export_status with job_id ${r.id} and wait_seconds '
            '$kMaxStatusWait until it says finished (do not start it '
            'again); cancel_export stops it. Folder: ${r.outputPath}\n'
            '${planned.map((x) => '- $x').join('\n')}$notes';
    }
    return ToolResult(text,
        isError: v.status == kJobFailed || v.status == kJobLost,
        structured: {
          'jobId': r.id,
          'status': v.status,
          'parts': true,
          'folder': r.outputPath,
          'outputPath': r.outputPath,
          'progressPercent': v.status == kJobFinished ? 100 : percent,
          'elapsedMs': v.elapsedMs,
          'etaMs': ?v.etaMs,
          'estimateMs': r.estimateMs,
          'planned': planned,
          'cutsMs': r.details['cutsMs'],
          'shape': r.details['shape'],
          'size': r.details['size'],
          'files': files,
          'error': ?r.error,
          'log': ?r.log,
          if (r.notes.isNotEmpty) 'warnings': r.notes,
        });
  }
}

/// "1:05.3": a cut's time with tenths.
String formatCutTime(int ms) {
  final tenths = (ms / 100).round();
  final s = tenths ~/ 10;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}.${tenths % 10}';
}
