#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
TFC - Onion-routed, endpoint secure messaging system
Copyright (C) 2013-2027  Markus Ottela

This file is part of TFC.

TFC is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License as published by the Free Software Foundation,
either version 3 of the License, or (at your option) any later version.

TFC is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with TFC. If not, see <https://www.gnu.org/licenses/>.
"""

from dataclasses import dataclass, replace
from datetime import datetime, timedelta
from typing import Optional as O

from src.common.packet_tracking import packet_status_text, PacketStatus, PacketTrackingEvent
from src.common.statics import ReplayLimits


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                           Styling / presentation                          │
# └───────────────────────────────────────────────────────────────────────────┘

ACTIVE_PACKET_STATUSES       = frozenset(('Sending', 'Resending'))
ERROR_PACKET_STATUSES        = frozenset(('MISSED', 'MISSING', 'CORRUPT', 'MIXED'))
BLOCKED_PACKET_STATUS_PREFIX = 'Blocked by '

DEFAULT_PACKET_HISTORY_LIMIT = int(ReplayLimits.PACKET_HISTORY_SIZE)
RELAY_SOURCE_BLOCKED_COUNT   = 12
RECEIVER_BLOCKED_START_INDEX = 64
RECEIVER_BLOCKED_COUNT       = 12

PACKET_TYPES           = ('Command', 'MC File', 'TM File', 'Message')
PACKET_STATUS_PROFILES = {'transmitter'       : ('Sent',) * 10 + ('Sending', 'Resending') + ('Queued',) * 4,
                          'relay_destination' : ('Sent',) * 10 + ('Sending',) + ('Queued',) * 4,
                          'receive'           : (('Received',) * 8 + ('MISSED', 'CORRUPT')    + ('Received', 'Sending', 'Queued'))}


@dataclass(frozen=True, slots=True)
class PacketTrackingRow:
    """One packet row displayed in the packet-tracking table."""
    packet_id     : O[int]
    timestamp     : datetime
    packet_type   : str
    direction     : str         = ''
    nick          : str         = ''
    src_dst       : str         = ''
    status        : str         = 'Queued'
    progress      : str         = ''
    shadow_row    : bool        = False
    corrupt_row   : bool        = False
    packet_id_end : O[int]      = None
    timestamp_end : O[datetime] = None
    observations  : int         = 1

    @property
    def is_active(self) -> bool:
        """Return True when the row represents an active send operation."""
        return self.status in ACTIVE_PACKET_STATUSES

    @property
    def is_error(self) -> bool:
        """Return True when the row represents a missed or corrupt packet."""
        return self.status in ERROR_PACKET_STATUSES

    @property
    def is_blocked(self) -> bool:
        """Return True when this packet is blocked by an earlier corrupt packet."""
        return self.status.startswith(BLOCKED_PACKET_STATUS_PREFIX)

    @property
    def blocks_later_packets(self) -> bool:
        """Return True when later packets wait for this missing or corrupt packet."""
        return self.is_error

    @property
    def can_resend(self) -> bool:
        """Return True when a Transmitter mock row should show an enabled resend button."""
        return self.packet_id is not None and not self.is_error


def group_packet_errors(rows: list[PacketTrackingRow]) -> list[PacketTrackingRow]:
    """Bundle runs of at least three consecutive errors without inventing packet IDs."""
    # A corrupt row can arrive before the missing-ID shadows that precede it.
    # Sort only uninterrupted numbered error runs; preserve surrounding observations.
    ordered: list[PacketTrackingRow] = []
    numbered_errors: list[PacketTrackingRow] = []
    for row in rows:
        if row.is_error and row.packet_id is not None:
            numbered_errors.append(row)
            continue
        ordered.extend(sorted(numbered_errors, key=lambda error: error.packet_id or 0))
        numbered_errors.clear()
        ordered.append(row)
    ordered.extend(sorted(numbered_errors, key=lambda error: error.packet_id or 0))
    rows = ordered

    grouped: list[PacketTrackingRow] = []

    start = 0
    while start < len(rows):
        first = rows[start]
        end   = start + 1
        if first.is_error:
            while end < len(rows) and rows[end].is_error:
                previous_id = rows[end - 1].packet_id
                next_id     = rows[end].packet_id
                if previous_id is None and next_id is None:
                    end += 1
                elif previous_id is not None and next_id == previous_id + 1:
                    end += 1
                else:
                    break

        count = end - start
        if count < 3:
            grouped.extend(rows[start:end])
        else:
            last     = rows[end - 1]
            statuses = {row.status for row in rows[start:end]}
            status   = next(iter(statuses)) if len(statuses) == 1 else 'MIXED'
            if status == 'MISSED':
                status = 'MISSING'
            grouped.append(replace(first,
                                   status        = status,
                                   shadow_row    = False,
                                   packet_id_end = last.packet_id,
                                   timestamp     = min(row.timestamp for row in rows[start:end]),
                                   timestamp_end = max(row.timestamp for row in rows[start:end]),
                                   observations  = count))
        start = end
    return grouped


def mock_packet_rows(start_packet_id   : int,
                     count             : int             = 150,
                     *,
                     force_direction   : O[str]          = None,
                     command_targets   : tuple[str, ...] = ('Receiver', 'Relay'),
                     command_direction : str             = 'To',
                     status_profile    : str             = 'receive',
                     ) -> list[PacketTrackingRow]:
    """Return deterministic mock packet rows for the first packet-tracking scaffold."""
    now      = datetime.now()
    nicks    = ('Alice', 'Bob', 'Carol', 'Dave', 'Eve', 'Mallory')
    src_dsts = ('abcde', 'bcdef', 'cdefg', 'defgh', 'efghi', 'fghij')

    command_targets = command_targets or ('Receiver',)

    rows: list[PacketTrackingRow] = []

    for index in range(count):
        # Create the packet's deterministic timestamp, type, status, and ID.
        packet_type = PACKET_TYPES[index % len(PACKET_TYPES)]
        status      = _mock_status(index, status_profile, start_packet_id)
        timestamp   = now - timedelta(seconds=(count - index) * 7)

        packet_id : O[int] = start_packet_id + index

        nick      = ''
        direction = force_direction or ('To' if index % 2 == 0 else 'From')

        # Add mock identity fields for commands and contact-bound payloads.
        if packet_type == 'Command':
            src_dst   = command_targets[(index // len(PACKET_TYPES)) % len(command_targets)]
            direction = command_direction
        else:
            nick    = nicks[index % len(nicks)]
            src_dst = src_dsts[index % len(src_dsts)]

        progress      = _mock_progress(index, status)
        shadow_row    = status == 'MISSED'
        corrupt_row   = status == 'CORRUPT'
        blocked_row   = status.startswith(BLOCKED_PACKET_STATUS_PREFIX)
        hide_metadata = shadow_row or corrupt_row or blocked_row

        # Some corrupt mock packets intentionally lack a recoverable packet ID.
        if corrupt_row and index % 4 == 0 and status_profile != 'relay_source_blocked':
            packet_id = None

        rows.append(PacketTrackingRow(
            packet_id   = packet_id,
            timestamp   = timestamp,
            packet_type = '' if hide_metadata else packet_type,
            direction   = '' if hide_metadata else direction,
            nick        = '' if hide_metadata else nick,
            src_dst     = '' if hide_metadata else src_dst,
            status      = status,
            progress    = progress,
            shadow_row  = shadow_row,
            corrupt_row = corrupt_row))

    return rows


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                             Backend connection                            │
# └───────────────────────────────────────────────────────────────────────────┘

def packet_tracking_row_from_event(event    : PacketTrackingEvent,
                                   existing : O[PacketTrackingRow] = None,
                                   ) -> PacketTrackingRow:
    """Return the row state produced by applying one event."""
    metadata    = event.metadata
    status      = packet_status_text(event)
    shadow_row  = event.status is PacketStatus.MISSED
    corrupt_row = event.status is PacketStatus.CORRUPT
    blocked_row = event.status is PacketStatus.BLOCKED
    packet_id   = event.packet_id
    if packet_id is None and existing is not None:
        packet_id = existing.packet_id

    # Error and blocked rows show only their status so stale identity fields cannot
    # make the row appear to describe the wrong packet.
    if shadow_row or corrupt_row or blocked_row:
        packet_type = ''
        direction   = ''
        nick        = ''
        src_dst     = ''
    elif metadata is not None:
        packet_type = metadata.packet_type.value
        direction   = metadata.traffic_direction.value
        nick        = metadata.nick
        src_dst     = metadata.src_dst
    elif existing is not None:
        packet_type = existing.packet_type
        direction   = existing.direction
        nick        = existing.nick
        src_dst     = existing.src_dst
    else:
        packet_type = ''
        direction   = ''
        nick        = ''
        src_dst     = ''

    if shadow_row or corrupt_row or blocked_row:
        progress = ''
    elif event.progress_current is None or event.progress_total is None:
        progress = existing.progress if existing is not None else ''
    else:
        progress = f'{event.progress_current}/{event.progress_total}'

    return PacketTrackingRow(packet_id   = packet_id,
                             timestamp   = event.timestamp,
                             packet_type = packet_type,
                             direction   = direction,
                             nick        = nick,
                             src_dst     = src_dst,
                             status      = status,
                             progress    = progress,
                             shadow_row  = shadow_row,
                             corrupt_row = corrupt_row)


# ┌───────────────────────────────────────────────────────────────────────────┐
# │                           Styling / presentation                          │
# └───────────────────────────────────────────────────────────────────────────┘

def _mock_status(index: int, status_profile: str, start_packet_id: int) -> str:
    """Return the mock status for one row."""
    if status_profile == 'relay_source_blocked':
        if index == 0:
            return 'CORRUPT'
        if index <= RELAY_SOURCE_BLOCKED_COUNT:
            return f'{BLOCKED_PACKET_STATUS_PREFIX}{start_packet_id}'

        statuses = PACKET_STATUS_PROFILES['receive']
        return statuses[(index - RELAY_SOURCE_BLOCKED_COUNT - 1) % len(statuses)]

    if status_profile == 'receiver_blocked':
        if index < RECEIVER_BLOCKED_START_INDEX:
            return 'Received'
        if index == RECEIVER_BLOCKED_START_INDEX:
            return 'MISSED'
        if index <= RECEIVER_BLOCKED_START_INDEX + RECEIVER_BLOCKED_COUNT:
            blocking_packet_id = start_packet_id + RECEIVER_BLOCKED_START_INDEX
            return f'{BLOCKED_PACKET_STATUS_PREFIX}{blocking_packet_id}'

        statuses     = PACKET_STATUS_PROFILES['receive']
        status_index = index - RECEIVER_BLOCKED_START_INDEX - RECEIVER_BLOCKED_COUNT - 1
        return statuses[status_index % len(statuses)]

    statuses = PACKET_STATUS_PROFILES[status_profile]
    return statuses[index % len(statuses)]


def _mock_progress(index: int, status: str) -> str:
    """Return varied mock replay progress values."""
    if status in ERROR_PACKET_STATUSES or status.startswith(BLOCKED_PACKET_STATUS_PREFIX):
        return ''

    total = 1 + (index % 3)
    if status == 'Queued':
        current = 0
    elif status in ACTIVE_PACKET_STATUSES:
        current = 1 + (index % total)
    else:
        current = total

    return f'{current}/{total}'
