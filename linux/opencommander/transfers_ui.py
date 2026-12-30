"""Concurrent durable transfers; controls never wait for provider I/O."""
import os
import sqlite3
import time
from pathlib import Path
from collections import Counter

from PySide6.QtCore import QEvent, QPoint, Qt, QThreadPool, QTimer, Signal
from PySide6.QtGui import QAction, QKeySequence
from PySide6.QtWidgets import (QApplication, QWidget, QVBoxLayout, QHBoxLayout, QLabel, QPushButton,
                              QToolButton, QScrollArea, QProgressBar, QButtonGroup, QFrame, QSizePolicy)
from .i18n import transfer_error_text
from .operations import Cancelled, MAX_COPY_SUFFIX_UNITS, history_error_key
from .platform_support import component_units
from .transfer_store import allows_alternate_name
from .controls import connection_path_label
from .formatting import human_duration, local_timestamp


PAGE_SIZE = 50
FINISHED_STATES = ('complete', 'cancelled')
TRANSFER_FILTERS = (
    ('transfer_filter_all', ()),
    ('transfer_filter_active', ('queued', 'waiting', 'running', 'pausing', 'cancelling')),
    ('transfer_filter_paused', ('paused',)),
    ('transfer_filter_failed', ('blocked',)),
    ('transfer_filter_completed', FINISHED_STATES),
)
TRANSFER_PHASES = {
    'planning': 'phase_planning', 'compressing': 'phase_compressing', 'downloading_archive': 'phase_archive_download',
    'extracting_archive': 'phase_archive_extract', 'exporting': 'phase_export',
    'downloading_cloud': 'phase_export', 'resuming': 'phase_resuming',
    'checking_partial': 'phase_check_partial', 'verifying': 'phase_verifying', 'verifying_provider': 'phase_verify_provider',
    'verifying_metadata': 'phase_verifying',
    'publishing': 'phase_publish', 'uploading': 'phase_upload', 'cleanup': 'phase_cleanup',
    'copying': 'phase_copying', 'moving': 'phase_moving', 'paused': 'transfer_state_paused',
    'cancelled': 'transfer_state_cancelled', 'complete': 'done',
}


class TransferSegments(QWidget):
    valueChanged = Signal(int)

    def __init__(self, options):
        super().__init__()
        row = QHBoxLayout(self)
        row.setContentsMargins(0, 0, 0, 0)
        row.setSpacing(1)
        self.group = QButtonGroup(self)
        for value, text in options:
            button = QToolButton()
            button.setObjectName('transferSegment')
            button.setText(text)
            button.setCheckable(True)
            self.group.addButton(button, value)
            row.addWidget(button)
        self.group.idToggled.connect(self.selection_changed)

    def selection_changed(self, value, checked):
        if checked:
            self.valueChanged.emit(value)

    def value(self):
        return self.group.checkedId()

    def setValue(self, value):
        self.group.button(value).setChecked(True)


class TransferTitle(QLabel):
    """Keep full accessible text while painting a single elided line."""
    def paintEvent(self, event):
        from PySide6.QtGui import QPainter
        painter = QPainter(self)
        painter.setFont(self.font())
        painter.setPen(self.palette().color(self.foregroundRole()))
        text = self.fontMetrics().elidedText(self.text(), Qt.ElideMiddle, self.contentsRect().width())
        painter.drawText(self.contentsRect(), Qt.AlignLeft | Qt.AlignVCenter, text)


def reservation_path(value):
    # Lexical paths plus local symlink aliases. Never resolve inside a provider.
    from .filesystem import remote_location
    path = Path(os.path.abspath(value))
    if os.name == 'nt':
        from .platform_support import canonical_path
        return canonical_path(path)
    prefix = Path(path.anchor)
    parts = path.parts[1:]
    for index, part in enumerate(parts):
        prefix = prefix / part
        if remote_location(prefix):
            return prefix.joinpath(*parts[index+1:])
        try:
            link = prefix.readlink() if prefix.is_symlink() else None
        except OSError:
            # An unavailable mount can hide an alias. Keep the unresolved
            # suffix reserved and let the worker verify the original mount.
            return prefix.joinpath(*parts[index+1:])
        if link is not None:
            prefix = Path(os.path.abspath(link if link.is_absolute() else prefix.parent / link))
            if remote_location(prefix):
                return prefix.joinpath(*parts[index+1:])
    return prefix


def resources(job):
    sources = [(Path(os.path.abspath(p)), bool(job.get('move'))) for p in job['sources']]
    if job.get('archive') and 'proof' not in job['archive']:
        sources += [(Path(p), False) for p in job['archive']['inputs']]
    targets = [Path(job['directory']) / Path(p).name for p in job['sources']]
    targets += [Path(root['target']) for root in job.get('roots') or [] if root.get('target')]
    if job.get('cloud_duplicate'):
        targets.append(Path(job['directory']))  # The provider decides which sibling name is available.
    if budget := job.get('component_budget'):
        limit, utf16 = budget
        if utf16 and os.name == 'posix' and allows_alternate_name(job) and not job.get('move'):
            from .linux_portable_names import portable_names
            for source in job['sources']:
                name = Path(source).name
                if mapped := portable_names([name]).get(name):
                    targets.append(Path(job['directory']) / mapped)
        if any(component_units(Path(source).name, utf16=utf16) + MAX_COPY_SUFFIX_UNITS > limit for source in job['sources']):
            # Shortening can move the sibling outside its usual name family.
            targets.append(Path(job['directory']))
    elif 'component_budget' not in job and allows_alternate_name(job):
        # Older jobs learn their limit in the worker after mount verification.
        targets.append(Path(job['directory']))
    if extraction := job.get('extraction'):
        if 'artifacts' not in extraction:
            sources += [(Path(p), False) for p in extraction['inputs']]
            targets.append(Path(job['directory']))
    paths = sources + [(p, True) for p in targets]
    return paths + [(reservation_path(p), write) for p, write in paths]


def conflicts(left, right):
    import re
    def family(path):
        # Keep-both may choose "photo (2).jpg" in the worker. Reserve that
        # filename family too, without statting a destination in the GUI.
        return Path(*(re.sub(r'(?: \([0-9]+\))+(?=\.[^.]+$|$)', '', part) for part in path.parts))
    left = left + [(family(path), write) for path, write in left]
    right = right + [(family(path), write) for path, write in right]
    return any((aw or bw) and (a == b or a in b.parents or b in a.parents)
               for a, aw in left for b, bw in right)


def incomplete_progress(byte_count, byte_total, file_count=None, file_total=0):
    fractions = [byte_count * 100 // byte_total] if byte_total else []
    if file_count is not None and file_total:
        fractions.append(file_count * 100 // file_total)
    return min(99, min(fractions, default=0))


class CopyEstimate:
    """Estimate from new work in this run only, while writes keep advancing."""
    def __init__(self):
        self.sample = None
        self.changed = 0

    def remaining(self, value, elapsed, rate):
        written = value['bytes_done'] - value.get('bytes_resumed', 0)
        if value['phase'] != 'copying' or not rate or written <= 0:
            self.sample = None
            return None
        if written != self.sample:
            self.sample = written
            self.changed = elapsed
        left = value['bytes_total'] - value['bytes_done']
        if left <= 0 or elapsed - self.changed >= 3:
            return None
        byte_eta = left / rate
        if value['files_total'] > 1:
            finished = value['files_done'] - value.get('files_resumed', 0)
            if elapsed < 1 or finished < 2:
                return None
            file_eta = (value['files_total'] - value['files_done']) * elapsed / finished
            if not byte_eta / 2 <= file_eta <= byte_eta * 2:
                return None
        return byte_eta


class TransferCard(QFrame):
    def __init__(self, manager, job):
        super().__init__()
        self.manager, self.job = manager, job
        self.setObjectName('historyCard')
        self.state = job['status'] if job['status'] != 'running' else 'paused'
        self.metrics = job.get('progress')
        self.started = None
        self.estimate = CopyEstimate()
        self.pause_requested_at = None
        self.previous_elapsed = job.get('elapsed', 0)
        self.error = job.get('error') or ''
        self.blocked_by = ()
        self.reserved = [] if self.state in FINISHED_STATES or job.get('blocked_trash') else resources(job)
        self.task = self.engine = None
        self.on_result = None
        self.pending_metrics = None
        layout = QVBoxLayout(self)
        layout.setContentsMargins(8, 3, 8, 3)
        layout.setSpacing(4)
        top = QHBoxLayout()
        self.title = TransferTitle()
        self.title.setObjectName('transferTitle')
        self.title.setTextFormat(Qt.PlainText)
        self.title.setWordWrap(False)
        top.addWidget(self.title, 1)
        self.progress = QProgressBar()
        self.progress.setTextVisible(False)
        self.progress.setFixedWidth(90)
        top.addWidget(self.progress, 0, Qt.AlignVCenter)
        self.minimize = QToolButton()
        self.minimize.setCheckable(True)
        self.minimize.setToolButtonStyle(Qt.ToolButtonIconOnly)
        top.addWidget(self.minimize)
        self.pause = QPushButton()
        self.resume = QPushButton()
        self.cancel = QPushButton()
        self.open_folder = QPushButton()
        self.forget = QPushButton()
        for button in (self.pause, self.resume, self.cancel, self.open_folder, self.forget):
            top.addWidget(button)
        self.pause.clicked.connect(lambda: manager.pause_one(job['id']))
        self.resume.clicked.connect(lambda: manager.resume_one(job['id']))
        self.cancel.clicked.connect(lambda: manager.cancel_one(job['id']))
        self.open_folder.clicked.connect(lambda: manager.open_destination(job['id']))
        self.forget.clicked.connect(lambda: manager.forget_finished(job['id']))
        layout.addLayout(top)
        self.route = QLabel()
        self.route.setTextFormat(Qt.PlainText)
        self.route.setWordWrap(True)
        layout.addWidget(self.route)
        self.details = QLabel()
        self.details.setTextFormat(Qt.PlainText)
        self.details.setWordWrap(True)
        self.details.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.details)
        # Long cloud paths must wrap within the viewport, rather than forcing
        # the whole card (including its controls) beyond the visible width.
        for label in (self.title, self.route, self.details):
            policy = label.sizePolicy()
            policy.setHorizontalPolicy(QSizePolicy.Ignored)
            label.setSizePolicy(policy)
            label.setMinimumWidth(0)
        self.copy_details = QPushButton()
        self.copy_details.clicked.connect(self.copy_report)
        layout.addWidget(self.copy_details, 0, Qt.AlignLeft)
        self.minimize.setChecked(manager.window.settings.value(
            'transfer_minimized/' + job['id'], True, type=bool))
        self.minimize.toggled.connect(self.set_minimized)
        self.set_minimized(self.minimize.isChecked(), save=False)
        self.render()

    def display_sources(self):
        if path := self.job.get('blocked_trash'):
            return [path]
        return self.job.get('archive', self.job.get('extraction', {})).get('inputs', self.job['sources'])

    def display_route(self):
        def label(value):
            path = Path(value)
            return connection_path_label(path, self.manager.window.connection_location(path)) or str(path)

        if path := self.job.get('blocked_trash'):
            return label(path)
        directory = Path(self.job['directory'])
        if name := self.job.get('new_folder') or self.job.get('new_file'):
            return label(directory / name)
        destination = directory / self.job['archive']['name'] if 'archive' in self.job else directory
        return ', '.join(label(value) for value in self.display_sources()) + ' → ' + label(destination)

    @property
    def upload_unconfirmed(self):
        return self.state == 'complete' and bool(self.job.get('external_unverified'))

    def set_minimized(self, minimized, save=True):
        self.route.setVisible(not minimized)
        self.details.setVisible(not minimized)
        self.copy_details.setVisible(not minimized)
        self.minimize.setArrowType(Qt.DownArrow if minimized else Qt.UpArrow)
        if save:
            self.manager.window.settings.setValue('transfer_minimized/' + self.job['id'], minimized)
        self.render()
        if save:
            self.manager.render()

    def render(self):
        from .ui import human_size
        if self.pending_metrics and self.pending_metrics[0] is not None:
            self.metrics = self.pending_metrics[0]
        language = self.manager.window.language
        error = self.error or self.job.get('last_error')
        errors = self.job.get('errors')
        failure = errors[-1] if errors else {}
        error_key = failure.get('key') if error == failure.get('message') else self.job.get('last_error_key')
        folder_check = self.engine.folder_check if self.engine and self.state in ('running', 'pausing') else None
        now = time.monotonic()
        # Settled cards need no repeated text/layout work. Active elapsed time
        # only changes once per second; fresh metrics still render at 250 ms.
        render_key = (language, self.manager.window.closing, self.state, self.error, error, error_key, self.blocked_by,
                      self.minimize.isChecked(), self.metrics, self.previous_elapsed, self.job.get('cancel_pending'),
                      int(now - self.started) if self.started else None,
                      folder_check, int(now - folder_check[2]) if folder_check else None)
        if getattr(self, '_render_key', None) == render_key:
            return self.details.text()
        self._render_key = render_key
        tr = self.manager.window.tr_key
        route = self.display_route()
        self.route.setText(route)
        self.route.setToolTip(route)
        self.copy_details.setText(tr('transfer_copy_details'))
        self.copy_details.setToolTip(tr('transfer_details_paths'))
        blocked_trash = self.job.get('blocked_trash')
        kind = tr('trash' if blocked_trash else 'extract' if self.job.get('extraction') else 'zip' if self.job.get('archive')
                  else 'new_folder' if self.job.get('new_folder')
                  else 'new_file' if self.job.get('new_file')
                  else 'duplicate' if self.job.get('cloud_duplicate')
                  else 'move' if self.job.get('move') else 'copy')
        sources = self.display_sources()
        name = self.job.get('new_folder') or self.job.get('new_file') or ', '.join(Path(p).name for p in sources)
        state = tr('done' if self.state == 'complete' else f'transfer_state_{self.state}')
        if self.upload_unconfirmed:
            state = tr('transfer_state_unconfirmed')
        if self.state == 'cancelled' and self.job.get('unverified_publication'):
            state += ' · ' + tr('transfer_destination_unverified')
        minimized = self.minimize.isChecked()
        if minimized and len(sources) > 1:
            name = f'{Path(sources[0]).name} · {len(sources)} {tr("items")}'
        if minimized and self.state == 'blocked':
            if blocked_trash or (self.error and error_key == 'history_error_read_only'):
                state = tr('history_error_read_only')
            elif error_key == 'history_error_space' and self.error:
                state = tr('transfer_space_compact') if language in ('de', 'en') else tr(error_key)
            else:
                state = tr('transfer_state_blocked_compact')
        if self.state in ('paused', 'blocked') and self.job.get('cancel_pending'):
            state = tr('transfer_state_cancelling')
        if self.state in ('paused', 'blocked') and self.job.get('waiting_destination'):
            state += ' · ' + tr('connection_reconnect')
        visual_state = 'unconfirmed' if self.upload_unconfirmed else self.state
        if self.title.property('transferState') != visual_state:
            self.title.setProperty('transferState', visual_state)
            self.title.style().unpolish(self.title)
            self.title.style().polish(self.title)
        self.title.setText(f'{kind} · {name} · {state}')
        self.minimize.setText(tr('transfer_details' if minimized else 'transfer_minimize'))
        self.minimize.setToolTip(tr('transfer_show_details' if minimized else 'transfer_show_compact'))
        self.minimize.setAccessibleName(self.minimize.toolTip())
        self.pause.setText(tr('pause'))
        self.pause.setToolTip(tr('transfer_pause_help'))
        self.resume.setText(tr('resume'))
        self.cancel.setText(tr('cancel'))
        can_pause = self.state in ('queued', 'waiting', 'running')
        self.pause.setVisible(can_pause or self.state == 'pausing')
        self.pause.setEnabled(can_pause and not self.manager.window.closing)
        self.resume.setVisible(not blocked_trash and self.state in ('paused', 'blocked'))
        self.resume.setEnabled(not self.manager.window.closing)
        self.cancel.setVisible(self.state not in ('complete', 'cancelled'))
        self.cancel.setEnabled(self.state != 'cancelling' and not self.manager.window.closing)
        self.open_folder.setText(tr('transfer_open_destination'))
        self.open_folder.setVisible(self.state == 'complete')
        self.open_folder.setEnabled(not self.manager.window.closing)
        self.forget.setText(tr('transfer_forget'))
        self.forget.setVisible(self.state in FINISHED_STATES)
        self.forget.setEnabled(not self.manager.window.closing)
        value = self.metrics
        details = state
        if value:
            count, total = value['bytes_done'], value['bytes_total']
            phase = value['phase']
            files_done, files_total = value['files_done'], value['files_total']
            download_destination = value.get('download_destination')
            cloud_source = bool(self.job.get('cloud_sources'))
            cloud_folder = files_total > 1 and bool(self.job.get('cloud_target') or cloud_source)
            displayed_files_done = (0 if cloud_source and files_total == 1 and phase == 'copying'
                                    and self.state != 'complete' else files_done)
            use_file_count = cloud_folder or not total
            percent = (100 if self.state == 'complete' else incomplete_progress(
                count, total, files_done if use_file_count else None, files_total))
            elapsed = self.previous_elapsed + (time.monotonic() - self.started if self.started else 0)
            self.progress.setRange(0, 0 if phase in ('planning', 'exporting', 'extracting_archive') and self.state == 'running' else 100)
            self.progress.setValue(percent)
            label = tr(TRANSFER_PHASES[phase]) if phase in TRANSFER_PHASES else kind
            if minimized:
                self.title.setText(f'{kind} · {name} · {state} · {percent}% · {human_size(count)} / {human_size(total)}')
            rate = max(0, count - value.get('bytes_resumed', 0)) / max(time.monotonic() - self.started, .001) if self.started else getattr(self, 'last_rate', 0) if self.state == 'complete' else 0
            if download_destination:
                rate = value.get('destination_write_rate', 0) if self.state == 'running' and phase == 'copying' else 0
            rate_text = f'{human_size(rate)}/s' if rate or not download_destination else '—'
            remaining = (self.estimate.remaining(value, now - self.started, rate)
                         if self.started and self.state == 'running' else None)
            clock = lambda seconds: human_duration(seconds, language)
            eta = f' · {tr("transfer_remaining")} {clock(remaining)}' if remaining is not None else ''
            files = tr('transfer_files')
            active_time = tr('transfer_active_time')
            details = (f'{label} · {percent}% · {human_size(count)} / {human_size(total)} · '
                       f'{displayed_files_done} / {files_total} {files}\n'
                       f'{active_time} {clock(elapsed)} · {rate_text}{eta}\n{value["name"]}')
            if phase == 'complete' and value.get('bytes_unknown'):
                details = f'{label} · {percent}% · — · {files_done} / {files_total} {files}\n{value["name"]}'
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {percent}% · {files_done} / {files_total} {files}')
            elif phase == 'planning' and 'scanned_files' in value:
                summary = f'{label} · {value["scanned_files"]} {files} · {human_size(value["scanned_bytes"])}'
                details = summary
                if value.get('staged_bytes'):
                    details += f'\n{tr("phase_copying")} · {human_size(value["staged_bytes"])}'
                details += f'\n{value["name"]}'
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {summary}')
            elif phase in ('exporting', 'extracting_archive'):
                details = f'{label} · {human_size(count)} · {value["files_done"]} {files}\n{value["name"]}'
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {label}')
            elif phase == 'downloading_cloud':
                fetched = human_size(value.get('download_bytes', 0))
                expected = human_size(value.get('download_total', 0))
                details += f'\n{label} · {fetched} / {expected}'
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {label} · {fetched} / {expected}')
            elif phase == 'verifying_provider':
                checked = min(total, value.get('provider_bytes_checked', 0))
                files_checked = value.get('provider_files_checked')
                check_percent = (100 if self.state == 'complete' else
                                 incomplete_progress(checked, total, files_checked, files_total))
                self.progress.setValue(check_percent)
                details = f'{label} · {check_percent}% · {human_size(checked)} / {human_size(total)}'
                if files_checked is not None and files_total:
                    details += f' · {min(files_checked, files_total)} / {files_total} {files}'
                details += f'\n{value["name"]}'
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {label} {check_percent}%')
            elif download_destination and phase in ('checking_partial', 'verifying', 'verifying_metadata'):
                copied = tr('transfer_already_copied')
                checked = tr('transfer_checked')
                if phase == 'checking_partial':
                    count = value.get('partial_written_total', count)
                    sample = f'{human_size(value.get("partial_bytes_checked", 0))} / {human_size(value.get("partial_bytes_total", 0))}'
                elif phase == 'verifying_metadata':
                    sample = f'{value.get("verify_entries_checked", 0)} / {value.get("verify_entries_total", 0)} {tr("items")}'
                else:
                    sample = f'{human_size(value.get("verify_bytes_checked", 0))} / {human_size(value.get("verify_bytes_total", total))}'
                details = (f'{label} · {percent}%\n{copied} · {human_size(count)} / {human_size(total)} · '
                           f'{files_done} / {files_total} {files}\n{checked} · {sample}\n{value["name"]}')
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {label} {percent}%')
            elif phase == 'verifying':
                checked = min(total, value.get('verify_bytes_checked', 0))
                check_percent = int(checked * 100 / total) if total else 0
                if (cloud_source or cloud_folder or value.get('verify_provider_snapshot')) and self.state != 'complete':
                    check_percent = min(99, check_percent)
                self.progress.setValue(check_percent)
                details = f'{label} · {check_percent}% · {human_size(checked)} / {human_size(total)}\n{value["name"]}'
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {label} {check_percent}%')
            elif phase == 'publishing':
                if self.state == 'running' and not download_destination:
                    self.progress.setRange(0, 0)
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {label}')
            if phase == 'resuming' and value.get('resume_files_total'):
                checked = value.get('resume_bytes_checked', 0)
                check_total = value.get('resume_bytes_total', 0)
                check_percent = min(100, int(checked * 100 / check_total)) if check_total else min(100, int(
                    value.get('resume_files_checked', 0) * 100 / value['resume_files_total']))
                # For downloads the saved-file check can finish before publication.
                self.progress.setValue(percent if cloud_source else check_percent)
                checking = tr('transfer_verification')
                copied = tr('transfer_already_copied')
                details = (f'{label} · {checking} {check_percent}%\n'
                           f'{copied}: {human_size(count)} / {human_size(total)} · '
                           f'{files_done} / {files_total} {files}\n'
                           f'{active_time} {clock(elapsed)}\n{value["name"]}')
                if minimized:
                    progress_text = f'{percent}%' if cloud_source else f'{checking} {check_percent}%'
                    self.title.setText(f'{kind} · {name} · {state} · {progress_text} · {human_size(count)} {copied.lower()}')
                details += (f'\n{tr("transfer_checked")}: '
                            f'{value.get("resume_files_checked", 0)} / {value["resume_files_total"]} '
                            f'{tr("transfer_saved_files")} · '
                            f'{human_size(value.get("resume_bytes_checked", 0))} / '
                            f'{human_size(value.get("resume_bytes_total", 0))}')
                if value.get('verification_source') == 'provider':
                    details += '\n' + tr('transfer_provider_verified')
        else:
            self.progress.setRange(0, 0 if self.state == 'running' else 100)
            self.progress.setValue(100 if self.state == 'complete' else 0)
        if folder_check:
            side, folder, started = folder_check
            label = tr('transfer_check_source_folder' if side == 'source' else 'transfer_check_destination_folder')
            waited = human_duration(now - started, language)
            check_status = f'{label} · {tr("transfer_wait")} {waited}'
            details += f'\n{check_status}\n{folder}'
            if minimized:
                self.title.setText(f'{check_status} · {folder.name or folder} · {state}')
        if self.state == 'pausing' and self.pause_requested_at is not None:
            waiting = human_duration(now - self.pause_requested_at, language)
            details += f'\n{tr("transfer_preparing_pause")} · {tr("transfer_wait")} {waiting}\n{tr("transfer_pause_pending")}'
        if error:
            summary = transfer_error_text(language, error_key, error)
            prefix = '' if self.error else tr('transfer_previous_error').rstrip(': ') + ': '
            details += '\n' + prefix + summary
        if notice := self.job.get('notice'):
            details += '\n' + notice
        if self.job.get('unverified_publication'):
            details += '\n' + tr('transfer_unverified_notice')
        if self.state == 'waiting' and self.blocked_by:
            blockers = ', '.join(self.blocked_by)
            details += '\n' + tr('transfer_waiting_jobs').format(jobs=blockers)
            details += '\n' + tr('transfer_resolve_blockers')
            if minimized:
                self.title.setText(f'{kind} · {name} · {state} · {blockers}')
        details = local_timestamp(self.job['created'], language) + '\n' + details
        self.details.setText(details)
        self.title.setToolTip(self.route.text() + '\n' + details)
        self.progress.setToolTip(details)
        return details

    def copy_report(self):
        from . import __version__
        details = self.render()
        from .platform_support import PLATFORM_NAME
        QApplication.clipboard().setText(f'OpenCommander {PLATFORM_NAME} {__version__}\n'
            f'ID: {self.job["id"]}\n{self.title.text()}\n{self.route.text()}\n{details}')
        self.manager.window.status.setText(self.manager.window.tr_key('transfer_details_copied'))


class TransferOverview(QWidget):
    def __init__(self, window):
        super().__init__(window)
        self.setObjectName('transferOverview')
        self.setAttribute(Qt.WA_StyledBackground, True)
        self.window = window
        if not window.settings.value('transfer_compact_layout_v1', False, type=bool):
            # Replace the old expanded-card default once; later user choices persist.
            for key in window.settings.allKeys():
                if key.startswith('transfer_minimized/'):
                    window.settings.setValue(key, True)
            window.settings.setValue('transfer_expanded', True)
            window.settings.setValue('transfer_compact_layout_v1', True)
        self.cards = {}
        self.active = {}
        self.generic_running = False
        self.matching_cards = ()
        self.visible_cards = ()
        self.keyboard_card = None
        self.page_index = 0
        self.keep_open = False
        self.pool = QThreadPool(self)
        self.pool.setMaxThreadCount(4)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        self.toggle = QToolButton()
        self.toggle.setToolButtonStyle(Qt.ToolButtonTextBesideIcon)
        self.toggle.setCheckable(True)
        self.toggle.setFocusPolicy(Qt.StrongFocus)
        self.toggle.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        header = QHBoxLayout()
        header.addWidget(self.toggle, 1)
        self.body = QWidget()
        self.body.setObjectName('transferBody')
        self.body.setAttribute(Qt.WA_StyledBackground, True)
        body = QVBoxLayout(self.body)
        body.setContentsMargins(0, 0, 0, 0)
        self.parallel_label = QLabel()
        header.addWidget(self.parallel_label)
        self.parallel = TransferSegments((value, str(value)) for value in range(1, 5))
        self.parallel.setValue(max(1, min(4, window.settings.value('transfer_parallel', 2, type=int))))
        header.addWidget(self.parallel)
        self.ntfs_checks = QToolButton()
        self.ntfs_checks.setText('NTFS ✓')
        self.ntfs_checks.setCheckable(True)
        self.ntfs_checks.setChecked(window.settings.value('extra_ntfs_checks', False, type=bool))
        self.ntfs_checks.toggled.connect(lambda enabled: window.settings.setValue('extra_ntfs_checks', enabled))
        header.addWidget(self.ntfs_checks)
        layout.addLayout(header)

        filter_row = QHBoxLayout()
        self.filters = TransferSegments(enumerate(window.tr_key(key) for key, _states in TRANSFER_FILTERS))
        self.filters.setValue(0)
        self.filters.valueChanged.connect(self.reset_view)
        filter_row.addWidget(self.filters)
        filter_row.addStretch()
        self.clear_button = QPushButton()
        self.clear_button.clicked.connect(self.clear_completed)
        filter_row.addWidget(self.clear_button)
        body.addLayout(filter_row)

        self.pages = QWidget()
        page_row = QHBoxLayout(self.pages)
        page_row.setContentsMargins(0, 0, 0, 0)
        self.newer_page = QPushButton()
        self.older_page = QPushButton()
        self.page_label = QLabel()
        self.newer_page.clicked.connect(lambda: self.change_page(-1))
        self.older_page.clicked.connect(lambda: self.change_page(1))
        for widget in (self.newer_page, self.page_label, self.older_page):
            page_row.addWidget(widget)
        page_row.addStretch()
        body.addWidget(self.pages)
        self.pages.hide()

        self.scroll = QScrollArea()
        self.scroll.setObjectName('transferScroll')
        self.scroll.setWidgetResizable(True)
        self.scroll.setMinimumHeight(38)
        self.scroll.setFrameShape(QFrame.NoFrame)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.items = QWidget()
        self.items.setObjectName('transferItems')
        self.items.setFocusPolicy(Qt.StrongFocus)
        self.items.installEventFilter(self)
        self.rows = QVBoxLayout(self.items)
        self.rows.setContentsMargins(0, 0, 0, 0)
        self.rows.setSpacing(3)
        self.empty = QLabel()
        self.empty.setObjectName('muted')
        self.rows.addWidget(self.empty)
        self.rows.addStretch()
        self.scroll.setWidget(self.items)
        body.addWidget(self.scroll)
        layout.addWidget(self.body)
        self.toggle.toggled.connect(self.set_expanded)
        close_view = QAction(self)
        close_view.setShortcut(QKeySequence('Esc'))
        close_view.setShortcutContext(Qt.WidgetWithChildrenShortcut)
        close_view.triggered.connect(self.leave_panel)
        self.addAction(close_view)
        self.toggle.setChecked(window.settings.value('transfer_expanded', True, type=bool))
        self.set_expanded(self.toggle.isChecked(), save=False)
        self.parallel.valueChanged.connect(self.limit_changed)
        self.timer = QTimer(self)
        self.timer.setInterval(250)
        self.timer.timeout.connect(self.render)
        window.main_scroll.verticalScrollBar().rangeChanged.connect(self.schedule_header_reveal)
        self.hide()

    def set_expanded(self, expanded, save=True):
        if not expanded:
            self.keep_open = False
        self.body.setVisible(expanded)
        self.parallel_label.setVisible(expanded)
        self.parallel.setVisible(expanded)
        self.ntfs_checks.setVisible(expanded and os.name == 'posix')
        self.toggle.setArrowType(Qt.DownArrow if expanded else Qt.RightArrow)
        if save:
            self.window.settings.setValue('transfer_expanded', expanded)
        if hasattr(self, 'timer'):
            self.render()
        if save and hasattr(self.window, 'transfers'):
            self.window.resize_transfer_panel(expanded)

    def focus_panel(self, identifier=None):
        self.keep_open = True
        self.show()
        self.toggle.setChecked(True)
        requested = self.cards.get(identifier)
        if requested is not None:
            self.filters.setValue(0)
        self.render()
        if self.visible_cards:
            self.items.setFocus(Qt.ShortcutFocusReason)
            if requested is not None:
                self.select_card(requested)
        else:
            self.toggle.setFocus(Qt.ShortcutFocusReason)
        self.reveal_header()

    def event(self, event):
        # Delete elsewhere in the window removes files. A focused queue control
        # must never send it to that window shortcut.
        if event.type() in (QEvent.ShortcutOverride, QEvent.KeyPress) and event.key() == Qt.Key_Delete:
            event.accept()
            return True
        return super().event(event)

    def eventFilter(self, watched, event):
        if watched is self.items:
            if event.type() == QEvent.FocusIn:
                if self.keyboard_card is None and self.visible_cards:
                    self.select_card(self.visible_cards[0])
                else:
                    self.update_card_focus()
                    self.reveal_card()
            if event.type() == QEvent.FocusOut:
                self.update_card_focus()
            if event.type() in (QEvent.ShortcutOverride, QEvent.KeyPress):
                key, modifiers = event.key(), event.modifiers() & ~Qt.KeypadModifier
                # Qt can deliver Shift+Tab as either Tab with Shift or Backtab.
                if (self.visible_cards and key in (Qt.Key_Tab, Qt.Key_Backtab)
                        and modifiers in (Qt.NoModifier, Qt.ShiftModifier)):
                    event.accept()
                    if event.type() == QEvent.KeyPress:
                        self.step_card(-1 if key == Qt.Key_Backtab or modifiers == Qt.ShiftModifier else 1)
                    return True
                if modifiers == Qt.NoModifier:
                    commands = {Qt.Key_Up: lambda: self.step_card(-1), Qt.Key_Down: lambda: self.step_card(1),
                                Qt.Key_Space: lambda: self.use_card_control('minimize'),
                                Qt.Key_Return: lambda: self.use_card_control('minimize'),
                                Qt.Key_Enter: lambda: self.use_card_control('minimize'),
                                Qt.Key_P: lambda: self.use_card_control('pause'),
                                Qt.Key_R: lambda: self.use_card_control('resume'),
                                Qt.Key_C: lambda: self.use_card_control('cancel'),
                                Qt.Key_O: lambda: self.use_card_control('open_folder'),
                                Qt.Key_Delete: lambda: self.use_card_control('forget')}
                    if self.keyboard_card in self.visible_cards and self.keyboard_card.details.isVisible():
                        commands[Qt.Key_PageUp] = lambda: self.scroll_card(-1)
                        commands[Qt.Key_PageDown] = lambda: self.scroll_card(1)
                elif modifiers == Qt.ShiftModifier:
                    commands = {Qt.Key_P: lambda: self.click_available(self.window.pause_button),
                                Qt.Key_R: lambda: self.click_available(self.window.resume_button)}
                elif modifiers == (Qt.ControlModifier | Qt.ShiftModifier):
                    commands = {Qt.Key_Delete: lambda: self.click_available(self.clear_button)}
                else:
                    commands = {}
                if key in commands:
                    event.accept()
                    if event.type() == QEvent.KeyPress and (not event.isAutoRepeat() or key in (Qt.Key_Up, Qt.Key_Down)):
                        commands[key]()
                    return True
        return super().eventFilter(watched, event)

    def step_card(self, delta):
        cards = self.matching_cards
        if not cards:
            return
        if self.keyboard_card in cards:
            index = (cards.index(self.keyboard_card) + delta) % len(cards)
            self.select_card(cards[index])
        else:
            self.select_card(self.visible_cards[0 if delta > 0 else -1])

    def select_card(self, card):
        self.keyboard_card = card
        index = self.matching_cards.index(card) // PAGE_SIZE
        if index != self.page_index:
            self.page_index = index
            self.render()
        self.update_card_focus()
        self.reveal_card()
        QTimer.singleShot(0, self, self.reveal_card)

    def update_card_focus(self):
        selected = self.keyboard_card if self.items.hasFocus() else None
        self.items.setAccessibleName(selected.title.text() if selected else self.toggle.text())
        for card in self.visible_cards:
            active = card is selected
            if card.property('keyboardSelected') != active:
                card.setProperty('keyboardSelected', active)
                card.style().unpolish(card)
                card.style().polish(card)

    def reveal_card(self):
        if self.items.hasFocus() and self.keyboard_card in self.visible_cards:
            self.rows.activate()
            title = self.keyboard_card.title
            if self.keyboard_card.details.isVisible():
                self.scroll_card(0)
                return
            self.scroll.ensureWidgetVisible(title, 0, 4)
            self.window.main_scroll.ensureWidgetVisible(title, 0, 8)

    def scroll_card(self, direction):
        card = self.keyboard_card
        if not self.items.hasFocus() or card not in self.visible_cards or not card.details.isVisible():
            return
        # Keep both nested scroll areas on this card, even when its report is taller than the panel.
        view = self.scroll.viewport()
        outer = self.window.main_scroll
        page = min(view.height(), outer.viewport().height())
        bar = self.scroll.verticalScrollBar()
        start = card.title.mapTo(self.items, QPoint()).y() - 3
        end = card.copy_details.mapTo(self.items, QPoint()).y() + card.copy_details.height() + 3
        top = view.mapTo(outer.viewport(), QPoint()).y()
        current = bar.value() + max(0, -top)
        desired = current + direction * max(1, page - card.fontMetrics().height())
        offset = max(start, min(end - page, desired)) if direction else start
        bar.setValue(offset)
        # At the bottom of the inner list the last page can start below its top edge.
        top += offset - bar.value()
        outer_bar = outer.verticalScrollBar()
        if top < 0:
            outer_bar.setValue(outer_bar.value() + top)
        elif top + page > outer.viewport().height():
            outer_bar.setValue(outer_bar.value() + top + page - outer.viewport().height())

    def use_card_control(self, name):
        if self.keyboard_card in self.visible_cards and not self.window.closing:
            self.click_available(getattr(self.keyboard_card, name))
            if name == 'minimize':
                QTimer.singleShot(0, self, self.reveal_card)

    @staticmethod
    def click_available(button):
        if button.isVisible() and button.isEnabled():
            button.click()

    def schedule_header_reveal(self, *_):
        if (self.toggle.hasFocus() or self.items.hasFocus()) and self.toggle.isChecked():
            # The scroll area is updating its range for the new content height.
            QTimer.singleShot(0, self, self.reveal_header)

    def reveal_header(self):
        if self.items.hasFocus() and self.keyboard_card in self.visible_cards:
            self.reveal_card()
        elif (self.toggle.hasFocus() or self.items.hasFocus()) and self.toggle.isChecked():
            self.window.main_scroll.ensureWidgetVisible(self.toggle, 0, 8)

    def leave_panel(self):
        self.keep_open = False
        self.toggle.setChecked(False)
        self.render()
        self.window.active.table.setFocus(Qt.ShortcutFocusReason)
        self.window.main_scroll.ensureWidgetVisible(self.window.active.table, 0, 8)

    def limit_changed(self, value):
        self.window.settings.setValue('transfer_parallel', value)
        self.pump()

    def add(self, job):
        if job['id'] not in self.cards:
            card = TransferCard(self, job)
            card.setParent(self.items)
            card.hide()
            self.cards[job['id']] = card
            if len(self.cards) > 1 and not self.window.settings.contains('transfer_expanded'):
                self.toggle.setChecked(True)
        self.show()
        return self.cards[job['id']]

    def submit(self, identifier, after=None, *, on_result=None):
        job = self.window.engine.transfers.get(identifier)
        if not job or job.get('blocked_trash') or identifier in self.active:
            if on_result is not None:
                on_result(None)
            return
        settings = self.window.settings
        pause_key = 'transfer_manual_pause/' + identifier
        if settings.contains(pause_key):
            settings.remove(pause_key)
            settings.sync()
        card = self.add(job)
        card.job = job
        if job.get('error'):
            card.job['last_error'] = job['error']
        card.after = after
        if card.on_result is not None:
            self.notify_result(card, None)
        card.on_result = on_result
        was_blocked = card.state == 'blocked'
        card.state, card.error = 'queued', ''
        if was_blocked:
            self.window.reload_history()
        if identifier not in {row[2] for row in self.window.operation_queue}:
            self.window.operation_queue.append((None, after, identifier))
        self.pump()

    @staticmethod
    def notify_result(card, value):
        callback, card.on_result = card.on_result, None
        if callback is not None:
            callback(value)

    def sync_busy(self):
        w = self.window
        if w.busy and not w.operation_running and not self.active and not self.generic_running:
            return  # A drive-disconnect worker owns the existing busy state.
        w.busy = bool(self.active) or self.generic_running
        w.operation_running = w.busy
        w.active_transfer_id = next(iter(self.active), None)
        w.actions['undo'].setEnabled(w.engine.can_undo and not w.busy)
        if w.busy:
            w.history_panel.disable_undo()

    def can_run_file_action(self, callback):
        reserved = getattr(callback, 'reserved', None)
        if reserved is None or self.generic_running:
            return False
        # Saved/paused transfers also retain their sources and destinations.
        return not any(conflicts(reserved, card.reserved) for card in self.cards.values()
                       if card.state not in ('complete', 'cancelled'))

    def pump(self):
        w = self.window
        if w.closing or self.generic_running or (w.busy and not w.operation_running):
            self.sync_busy()
            self.render()
            return
        waiting_file_action = False
        for callback, after, identifier in list(w.operation_queue):
            if identifier is None:
                if waiting_file_action:
                    continue
                if hasattr(callback, 'reserved'):
                    if not self.can_run_file_action(callback):
                        # A resumed transfer may be queued behind the action
                        # that is waiting for it to release its reservation.
                        waiting_file_action = True
                        continue
                elif self.active or w.transfers_paused:
                    break
                w.operation_queue.remove((callback, after, identifier))
                w.run_operation(callback, after)
                break
            if w.transfers_paused:
                continue
            if len(self.active) >= self.parallel.value():
                break
            card = self.cards[identifier]
            prior = [c for c in self.cards.values() if c is not card and c.state not in ('complete', 'cancelled')
                     and (c.job['created'] < card.job['created'] or c.job['id'] in self.active)]
            blockers = [c for c in prior if conflicts(card.reserved, c.reserved)]
            card.blocked_by = tuple(', '.join(Path(p).name for p in c.job.get('extraction', {}).get('inputs', c.job['sources']))
                                    + ' [' + c.job['id'][:8] + ']' for c in blockers)
            if blockers:
                card.state = 'waiting'
                continue
            w.operation_queue.remove((callback, after, identifier))
            self.start(card)
        self.sync_busy()
        self.render()

    def start(self, card, discard=False):
        from .ui import Task
        discard = discard or card.job.get('cancel_pending', False)
        w = self.window
        engine = w.engine if not any(c.engine is w.engine for c in self.active.values()) and not self.generic_running else w.engine.fork()
        engine.cancel.clear()
        engine.pause.clear()
        def report_written_bytes(_count, name):
            if engine.resuming_copy is not None:
                engine.report_transfer('copying', name)

        engine.progress = report_written_bytes
        card.engine = engine
        card.state = 'cancelling' if discard else 'running'
        card.started = time.monotonic()
        card.estimate = CopyEstimate()
        card.pause_requested_at = None
        card.previous_elapsed = card.job.get('elapsed', 0)
        # Keep saved progress while mount checks or worker startup are pending.
        if card.metrics:
            card.metrics = dict(card.metrics, bytes_resumed=card.metrics['bytes_done'],
                                phase=card.metrics['phase'] if discard else 'resuming')
        identifier = card.job['id']
        self.active[identifier] = card
        w.status.setText(w.tr_key('working'))
        def work():
            if discard:
                from .resumable_copy import discard as remove
                return remove(engine, identifier)
            return w.run_copy_job(identifier, engine)
        task = Task(work)
        card.task = task
        pending = [None]
        card.pending_metrics = pending
        def report(value):
            # Replace one immutable snapshot; only the GUI timer touches widgets.
            # Even a blocked syscall leaves the last completed block visible.
            pending[0] = value
        engine.metrics_report = report
        task.signals.result.connect(lambda value, error: self.done(card, value, error), Qt.QueuedConnection)
        self.pool.start(task)
        self.sync_busy()

    def done(self, card, value, error):
        w = self.window
        identifier = card.job['id']
        saved = w.engine.transfers.get(identifier)
        finished = w.engine.transfers.finished_card(identifier) if saved is None else None
        if saved is None:
            w.settings.remove('transfer_manual_pause/' + identifier)
        if card.pending_metrics and card.pending_metrics[0] is not None:
            card.metrics = card.pending_metrics[0]
        card.pending_metrics = None
        duration = time.monotonic() - card.started
        card.last_rate = max(0, card.metrics['bytes_done'] - card.metrics.get('bytes_resumed', 0)) / max(duration, .001) if card.metrics else 0
        card.previous_elapsed += duration
        card.started = None
        card.state = saved['status'] if saved else 'cancelled' if isinstance(error, Cancelled) or card.state == 'cancelling' else 'complete'
        if saved:
            card.job = saved
            card.reserved = resources(saved)
            card.error = saved.get('error') or ''
            card.metrics = saved.get('progress') or card.metrics
        elif finished:
            card.job, card.state = finished, finished['status']
            card.metrics = finished['progress'] or card.metrics
            card.reserved = []
            card.error = ''
        else:
            w.settings.remove('transfer_minimized/' + identifier)
            card.error = ''
            if error and not isinstance(error, Cancelled):
                card.error = str(error)
            elif isinstance(value, dict):
                card.error = '\n'.join(value.get('warnings', []) + value.get('archive_failures', []))
        card.engine.metrics_report = lambda _: None
        card.engine.progress = lambda *_: None
        self.active.pop(identifier, None)
        card.engine = card.task = None
        self.notify_result(card, value if not error and finished and finished['status'] == 'complete' else None)
        self.sync_busy()
        details = card.render()
        if not self.active:
            w.transfer_details.setText(card.title.text() if card.minimize.isChecked() else details)
            w.transfer_details.show()
            w.progress.hide()
        reason = history_error_key(error) if not isinstance(error, Cancelled) else None
        if saved and saved['status'] == 'blocked' and saved.get('errors'):
            failure = saved['errors'][-1]
            if failure.get('message') == card.error:
                reason = failure.get('key') or reason
        w.status.setText(w.tr_key(reason) if reason else card.title.text())
        if not w.closing:
            w.reload_history()
            if hasattr(w, 'cloud_listings'):
                w.cloud_listings.invalidate()
            w.refresh_all()
        if not error and getattr(card, 'after', None) and not w.closing:
            card.after(value)
        w.operation_finished.emit(error)
        self.pump()
        if not w.busy and not w.operation_queue:
            w.cancel_requested = False

    def pause_one(self, identifier):
        card = self.cards[identifier]
        if not self.window.closing and card.state in ('running', 'queued', 'waiting'):
            # User pauses survive restart. Shutdown pauses only checkpoint the copy.
            settings = self.window.settings
            settings.setValue('transfer_manual_pause/' + identifier, True)
            settings.sync()
        if identifier in self.active and card.state == 'running':
            card.state = 'pausing'
            card.pause_requested_at = time.monotonic()
            card.engine.pause.set()
            card.engine.cancel.set()
        elif identifier not in self.active and card.state in ('queued', 'waiting'):
            self.window.operation_queue[:] = [row for row in self.window.operation_queue if row[2] != identifier]
            card.state = 'paused'
            card.job['status'] = 'paused'
            self.window.engine.transfers.save(card.job)
            self.notify_result(card, None)
        self.render()

    def pause_all(self):
        self.window.transfers_paused = True
        for identifier in self.cards:
            self.pause_one(identifier)
        self.render()

    def resume_one(self, identifier):
        if self.window.closing or identifier in self.active:
            return
        self.window.transfers_paused = False
        self.submit(identifier, getattr(self.cards[identifier], 'after', None))

    def restore(self, automatic=False):
        w = self.window
        if w.closing or w.engine.transfers.error:
            return
        w.transfers_paused = False
        for card in w.engine.transfers.finished_cards():
            self.add(card)
        for job in w.engine.transfers.jobs():
            roots = job.get('roots')
            identifier = job['id']
            pending_cancel = job.get('cancel_pending')
            interrupted_download = automatic and roots and job['status'] == 'running' and job.get('recover_cloud_download')
            # The files are already published, but the queue still owns the
            # job. A storage retry must not silently commit its missing receipt.
            awaits_receipt = (automatic and roots and (job.get('cloud_sources') or job.get('cloud_target'))
                              and all(root['status'] == 'done' or
                                      (root['status'] == 'cleanup' and root.get('originals_retained'))
                                      for root in roots))
            if pending_cancel or interrupted_download or (awaits_receipt and job['status'] == 'running'):
                try:
                    if pending_cancel:
                        if job['status'] not in ('paused', 'blocked'):
                            job['status'] = 'blocked'
                    elif interrupted_download:
                        job['progress'] = w.engine.transfers.interrupted_download_progress(job)
                        w.settings.setValue('transfer_manual_pause/' + identifier, True)
                        w.settings.sync()
                    if not pending_cancel:
                        job['status'] = 'paused'
                    w.engine.transfers.save(job)
                except (OSError, sqlite3.Error) as error:
                    w.engine.transfers.error = str(error)
                    w.status.setText(str(error))
                    w.retry_transfer_storage_button.show()
                    return
            self.add(job)
            if automatic and (pending_cancel or awaits_receipt or job.get('waiting_destination') or job['status'] == 'blocked' or
                              w.settings.value('transfer_manual_pause/' + identifier, False, type=bool)):
                continue
            self.submit(identifier)
        self.pump()
        if any(card.state == 'blocked' for card in self.cards.values()):
            w.reload_history()

    def cancel_one(self, identifier):
        if self.window.closing:
            return
        card = self.cards[identifier]
        if card.job.get('blocked_trash'):
            try:
                self.window.engine.transfers.delete(identifier)
            except (RuntimeError, sqlite3.Error) as error:
                self.window.status.setText(str(error))
                return
            self.cards.pop(identifier)
            self.window.settings.remove('transfer_minimized/' + identifier)
            card.hide()
            card.deleteLater()
        elif card.state not in ('complete', 'cancelled'):
            try:
                self.window.engine.transfers.request_cancel(identifier)
            except (OSError, RuntimeError, sqlite3.Error) as error:
                self.window.status.setText(str(error))
                return
            card.job['cancel_pending'] = True
            if identifier in self.active:
                card.engine.pause.clear()
                card.engine.cancel.set()
                card.state = 'cancelling'
            else:
                self.window.operation_queue[:] = [row for row in self.window.operation_queue if row[2] != identifier]
                self.start(card, discard=True)
        self.render()

    def cancel_all(self):
        w = self.window
        queued = list(w.operation_queue)
        w.operation_queue.clear()
        for callback, _, identifier in queued:
            if identifier is None and getattr(callback, 'finished', None):
                callback.finished(None, Cancelled('Abgebrochen / Cancelled'))
        w.transfers_paused = False
        w.cancel_requested = True
        if self.generic_running:
            self.generic_engine.pause.clear()
            self.generic_engine.cancel.set()
        for job in w.engine.transfers.jobs():
            self.add(job)
        for identifier, card in list(self.cards.items()):
            if card.state not in ('complete', 'cancelled'):
                self.cancel_one(identifier)
        self.sync_busy()
        self.render()

    def open_destination(self, identifier):
        card = self.cards.get(identifier)
        if card is not None and card.state == 'complete' and not self.window.closing:
            pane = self.window.active
            pane.navigate(Path(card.job['directory']))
            pane.table.setFocus(Qt.ShortcutFocusReason)
            self.window.main_scroll.ensureWidgetVisible(pane.table, 0, 8)

    def forget_finished(self, identifier):
        card = self.cards.get(identifier)
        if card is None or card.state not in FINISHED_STATES or identifier in self.active or self.window.closing:
            return
        # Finished cards are presentation only. History and recovery are owned
        # by the file engine and untouched here.
        if not self.forget_saved_cards((identifier,)):
            return
        self.cards.pop(identifier)
        self.window.settings.remove('transfer_minimized/' + identifier)
        self.render()
        card.deleteLater()

    def clear_completed(self):
        if self.window.closing:
            return
        identifiers = [identifier for identifier, card in self.cards.items()
                       if card.state == 'complete' and identifier not in self.active]
        if not self.forget_saved_cards(identifiers):
            return
        removed = [self.cards.pop(identifier) for identifier in identifiers]
        self.setVisible(bool(self.cards) or self.keep_open)
        self.reset_view()
        for card in removed:
            self.window.settings.remove('transfer_minimized/' + card.job['id'])
            card.deleteLater()

    def forget_saved_cards(self, identifiers):
        try:
            self.window.engine.transfers.forget_cards(identifiers)
        except (RuntimeError, sqlite3.Error) as error:
            status = ('Auftragskarten konnten nicht entfernt werden' if self.window.language == 'de'
                      else 'Could not remove transfer cards')
            self.window.status.setText(f'{status} · {error}')
            return False
        return True

    def reset_view(self):
        self.page_index = 0
        self.scroll.verticalScrollBar().setValue(0)
        self.render()

    def change_page(self, delta):
        self.page_index += delta
        self.scroll.verticalScrollBar().setValue(0)
        self.render()

    def render_page(self, counts):
        tr = self.window.tr_key
        for index, (key, states) in enumerate(TRANSFER_FILTERS):
            count = sum(counts[state] for state in states) if states else len(self.cards)
            label = tr(key)
            self.filters.group.button(index).setText(f'{label} ({count})' if count else label)
        self.filters.setAccessibleName(tr('transfer_filter_access'))

        states = TRANSFER_FILTERS[self.filters.value()][1]
        matching = self.matching_cards = sorted((card for card in self.cards.values() if not states or card.state in states),
                                                key=lambda card: card.job['created'], reverse=True)
        page_count = max(1, (len(matching) + PAGE_SIZE - 1) // PAGE_SIZE)
        index = max(0, min(self.page_index, page_count - 1))
        if index != self.page_index:
            self.scroll.verticalScrollBar().setValue(0)
        self.page_index = index
        shown = tuple(matching[index * PAGE_SIZE:(index + 1) * PAGE_SIZE])
        if shown != self.visible_cards:
            for card in self.visible_cards:
                self.rows.removeWidget(card)
                card.hide()
            for row, card in enumerate(shown):
                self.rows.insertWidget(row, card)
                card.show()
            self.visible_cards = shown
        if self.keyboard_card not in shown:
            self.keyboard_card = None
        self.update_card_focus()

        self.empty.setText(tr('transfer_empty'))
        self.empty.setVisible(not shown)
        self.newer_page.setText(tr('transfer_newer'))
        self.older_page.setText(tr('transfer_older'))
        self.newer_page.setEnabled(index > 0)
        self.older_page.setEnabled(index + 1 < page_count)
        self.page_label.setText(tr('transfer_page').format(page=index + 1, pages=page_count, count=len(matching))
                                if page_count > 1 else '')
        self.pages.setVisible(page_count > 1)

    def render(self):
        w = self.window
        tr = w.tr_key
        counts = Counter(card.state for card in self.cards.values())
        active = len(self.active)
        queued = len(w.operation_queue)
        paused = counts['paused'] + counts['blocked']
        parts = []
        if active:
            parts.append(f'{active} {tr("transfer_summary_active")}')
        if queued:
            parts.append(f'{queued} {tr("transfer_summary_queued")}')
        if paused:
            parts.append(f'{paused} {tr("transfer_summary_paused")}')
        if counts['blocked']:
            parts.append(f'{counts["blocked"]} {tr("transfer_summary_failed")}')
        # Keep the upload warning visible even when all cards are collapsed.
        unconfirmed = sum(card.upload_unconfirmed for card in self.cards.values())
        completed = counts['complete'] - unconfirmed
        summary_parts = parts.copy()
        if not parts and (completed or not unconfirmed):
            summary_parts.append(f'{completed} {tr("transfer_summary_completed")}')
        if unconfirmed:
            summary_parts.append(f'{unconfirmed} {tr("transfer_state_unconfirmed")}')
        summary = ' · '.join(summary_parts)
        self.toggle.setText(f'{tr("transfers")} · {summary}')
        parallel = tr('transfer_parallel').rstrip(' :：')
        self.ntfs_checks.setToolTip(tr('transfer_ntfs_checks'))
        self.ntfs_checks.setAccessibleName(tr('transfer_ntfs_checks'))
        self.parallel_label.setText(f'{parallel} {active}/{self.parallel.value()}')
        self.parallel.setAccessibleName(tr('transfer_parallel_access').rstrip(' :：'))
        self.clear_button.setText(tr('transfer_clear_complete'))
        self.clear_button.setVisible(bool(counts['complete']))
        self.render_page(counts)
        w.queue_label.setToolTip('\n'.join(getattr(row[0], 'label', 'Dateivorgang / File operation') for row in w.operation_queue if row[2] is None))
        w.queue_label.setText(' · '.join(parts[1:] if active else parts))
        can_pause = any(counts[state] for state in ('queued', 'waiting', 'running'))
        w.pause_button.setVisible(bool(active or can_pause) and not w.closing)
        w.pause_button.setText(tr('transfer_pause_all'))
        w.pause_button.setEnabled(can_pause)
        w.resume_button.setVisible(bool(paused or w.transfers_paused) and not w.closing)
        w.resume_button.setText(tr('transfer_resume_all'))
        w.resume_button.setEnabled(True)
        w.cancel_button.setVisible(not w.disconnecting_device and (w.busy or bool(paused or queued)))
        for card in dict.fromkeys((*self.visible_cards, *self.active.values())):
            details = card.render()
            if active == 1 and card.job['id'] in self.active and not self.generic_running:
                w.transfer_details.setText(card.title.text() + ('' if card.minimize.isChecked() else '\n' + details))
                w.transfer_details.show()
                w.progress.setRange(card.progress.minimum(), card.progress.maximum())
                w.progress.setValue(card.progress.value())
                w.progress.show()
        if active and not self.timer.isActive():
            self.timer.start()
        elif not active:
            self.timer.stop()
        if active > 1 and not self.generic_running:
            w.transfer_details.setText(self.toggle.text())
            w.transfer_details.show()
            w.progress.hide()
        # Expanded cards already contain progress and details. Keep the legacy
        # summary only when the overview is collapsed (or for generic actions).
        if self.cards and not self.generic_running:
            w.transfer_details.hide()
            if not w.disconnecting_device:
                w.progress.hide()
        if hasattr(w, 'transfer_area'):
            visible = self.keep_open or bool(self.cards) or not w.transfer_details.isHidden()
            was_hidden = w.transfer_area.isHidden()
            w.transfer_area.setVisible(visible)
            geometry_key = (self.toggle.isChecked(), not self.pages.isHidden(),
                            tuple(card.minimize.isChecked() for card in self.visible_cards[:3]))
            if visible and (was_hidden or (geometry_key != getattr(self, '_geometry_key', None) and not w.settings.contains('transfer_panel_height'))):
                w.resize_transfer_panel(self.toggle.isChecked())
            self._geometry_key = geometry_key
