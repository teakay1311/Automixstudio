"""Multitrack Mixer, Inter-Track Masking (M_ij), Decision Integration & Bounded Optimizer (`MIX-02,04,05`)."""

from __future__ import annotations

from functools import lru_cache
from typing import Any

import numpy as np

from .analyzer import ERB_EDGES_HZ, _extract_features, analyze_audio
from .decision import detect_issues_and_plan
from .dsp import apply_effect, clamp_params, pan_and_gain, timing_segment
from .graph import (BLOCK_SIZE, CROSSFADE, apply_persisted_chain, automation_blocks, render_processing_graph,
                    resolve_parameters, timing_parameters, track_gain_db)
from .role_classifier import ROLE_PROFILES


def _erb_importance_weights() -> np.ndarray:
    centers = 0.5 * (ERB_EDGES_HZ[:-1] + ERB_EDGES_HZ[1:])
    w = np.empty(len(centers), dtype=np.float64)
    for idx, fc in enumerate(centers):
        if fc < 250.0 or fc > 8000.0:
            w[idx] = 0.05
        elif fc < 500.0 or fc > 4000.0:
            w[idx] = 0.20
        else:
            w[idx] = 1.00
    w /= max(1e-9, float(np.sum(w)))
    return w


ERB_WEIGHTS = _erb_importance_weights()


def _erb_band(frequency):
    return int(np.searchsorted(ERB_EDGES_HZ[1:-1], frequency, side="right"))


@lru_cache(maxsize=6)
def _edge_weight(hop, index, bins):
    # Hann-windowed Fourier bins share sample noise. Whiten their real
    # quadratures before estimating frequency variance.
    phase = 2*np.pi*np.arange(index-1,index-1+bins)[:,None]*np.arange(hop)/hop
    waves = np.concatenate((np.cos(phase),-np.sin(phase)))*np.hanning(hop)
    covariance = waves @ waves.T
    return np.sqrt(np.mean(np.diag(covariance)))*np.linalg.inv(np.linalg.cholesky(covariance))


@lru_cache(maxsize=12)
def _edge_templates(sr, hop, index, companion, bins):
    """Fit channel phases independently. Project the higher tone out first."""
    hz = index * sr / hop + (np.arange(-4., 4.01, .125) if index != 2 else np.arange(-3., 3.01, .125))
    phase = 2 * np.pi * hz[:, None] * np.arange(hop) / sr
    waves = [np.sin(phase), np.cos(phase)]
    companions = companion if isinstance(companion, tuple) else (companion,) if companion else ()
    for distance in companions:
        # At the low edge the next peak can be the second harmonic. At the
        # high edge an independent peak two bins above can share a Hann bin.
        higher = 2 * phase if index == 2 and distance == 2 else np.broadcast_to(
            2 * np.pi * (index + distance) * np.arange(hop) / hop, phase.shape)
        waves = [np.sin(higher), np.cos(higher), *waves]
    windowed = np.stack(waves, axis=-1) * np.hanning(hop)[None, :, None]
    spectrum = np.fft.rfft(windowed, axis=1)[:, index-1:index-1+bins]
    observations = np.concatenate((spectrum.real, spectrum.imag), axis=1)
    if bins == 7:
        observations = _edge_weight(hop,index,bins) @ observations
    basis, _ = np.linalg.qr(observations)
    return hz, basis


def _edge_fit(local, sr, hop, index, companion, *, score=False):
    grid, basis = _edge_templates(sr, hop, index, companion, local.shape[-1])
    components = np.concatenate((local.real, local.imag), axis=2).astype(float)
    if local.shape[-1] == 7:
        components = components @ _edge_weight(hop,index,7).T
    projection = np.einsum("cti,fij->ctfj", components, basis, optimize=True)
    channel_fit = np.sum(projection ** 2, axis=3)
    fitted = channel_fit.sum(axis=0)
    total = np.sum(components ** 2, axis=(0, 2))
    rows = np.arange(len(total))
    best = fitted.argmax(axis=1)
    peak = fitted[rows, best]
    reliable = (peak >= .99 * total) & (best > 0) & (best < len(grid)-1)
    if companion:
        # Energy explained only by the higher tone is not evidence of a root.
        root = np.sum(projection[:, rows, best, -2:] ** 2, axis=(0, 2))
        reliable &= root > .01 * total
    # Interpolate before comparing with the inclusive limits. A five-point
    # slope removes the asymmetric three-point bias at an exact grid boundary.
    mid = np.clip(best, 2, len(grid) - 3)
    left, right = fitted[rows, mid-1], fitted[rows, mid+1]
    slope = (8 * (right - left) + fitted[rows, mid-2] - fitted[rows, mid+2]) / 12
    curvature = 2 * fitted[rows, mid] - left - right
    offset = np.divide(slope, curvature, out=np.zeros_like(slope),
                       where=(mid == best) & (curvature > 0))
    # Near either end of the grid only a bounded three-point fit is available.
    boundary = (mid != best) & reliable
    if boundary.any():
        ix = rows[boundary]
        m = best[ix]
        l, r = fitted[ix, m-1], fitted[ix, m+1]
        bend = 2 * peak[ix] - l - r
        offset[ix] = np.divide(.5 * (r - l), bend, out=np.zeros_like(l), where=bend > 0)
    offset = np.clip(offset, -.5, .5)
    frequency = grid[best] + offset * (grid[1] - grid[0])
    if not score:
        return frequency, reliable

    # Evaluate the local fourth-degree interpolant of explained energy at
    # the refined frequency. All competing fits see identical observations.
    fourth = (fitted[rows, mid-2] + fitted[rows, mid+2] - 2 * fitted[rows, mid] + 4 * curvature) / 24
    third = (right - left) / 2 - slope
    refined = peak + offset * (slope + offset * (-curvature / 2 - fourth + offset * (third + offset * fourth)))
    if boundary.any():
        refined[ix] = peak[ix] + .5 * bend * offset[ix] ** 2
    n = components.shape[0] * components.shape[2]
    # One free frequency, plus sine/cosine coefficients per channel and tone.
    k = 1 + components.shape[0] * basis.shape[2]
    residual = np.maximum(1 - refined / np.maximum(total, 1e-30), np.finfo(float).eps)
    bic = n * np.log(residual) + k * np.log(n)

    radius = np.zeros_like(frequency)
    if local.shape[-1] == 7:
        values = channel_fit
        ch_peak = values[:, rows, best]
        ch_left, ch_right = values[:, rows, mid-1], values[:, rows, mid+1]
        ch_curve = 2*values[:, rows, mid] - ch_left - ch_right
        ch_slope = (8*(ch_right-ch_left) + values[:, rows, mid-2] - values[:, rows, mid+2])/12
        ch_fourth = (values[:, rows, mid-2] + values[:, rows, mid+2] - 2*values[:, rows, mid] + 4*ch_curve)/24
        ch_third = (ch_right-ch_left)/2 - ch_slope
        ch_refined = ch_peak + offset*(ch_slope + offset*(-ch_curve/2-ch_fourth + offset*(ch_third+offset*ch_fourth)))
        if boundary.any():
            ch_bend = 2*ch_peak[:,ix] - values[:,ix,m-1] - values[:,ix,m+1]
            ch_refined[:,ix] = ch_peak[:,ix] + .5*ch_bend*offset[ix]**2
            ch_curve[:,ix] = ch_bend
        channel_total = np.sum(components**2, axis=2)
        error = np.maximum(channel_total-ch_refined, np.finfo(float).eps*channel_total)
        dof = components.shape[2] - basis.shape[2] - 1
        variance = error / dof
        # The explained-energy curvature is twice the profiled information.
        uncertainty = np.sqrt(np.divide(2*variance*(grid[1]-grid[0])**2, ch_curve,
                                         out=np.full_like(variance, np.inf), where=ch_curve>0))
        root_power = np.sum(projection[:, rows, best, -2:]**2, axis=2)
        relevant = root_power > .01*channel_total
        radius = 3*np.max(np.where(relevant, uncertainty, 0), axis=0)
        without = np.maximum(residual + root_power.sum(axis=0)/np.maximum(total,1e-30), np.finfo(float).eps)
        no_root = n*np.log(without) + (k-1-2*components.shape[0])*np.log(n)
        reliable &= relevant.any(axis=0) & (no_root-bic >= 6) & np.isfinite(radius)
    return frequency, np.where(reliable, bic, np.inf), root if companion else peak, radius


_EDGE_ROOT_SEED_OFFSETS = (-6., 4.)
_EDGE_ACCEPT_HZ = (39.75, 180.25)


@lru_cache(maxsize=3)
def _edge_dictionary(sr, hop, index, bins):
    """Hann spectra of unit quadratures, sampled once for sub-bin refinement."""
    step = .25
    width = sr / hop
    seed_min, seed_max = _EDGE_ROOT_SEED_OFFSETS
    # Search boundaries must stay outside the entire accepted band. A valid
    # frequency touching a seed boundary still needs an unconstrained fit.
    bounds = (min(seed_min, _EDGE_ACCEPT_HZ[0] - 1 - index*width),
              max(seed_max, _EDGE_ACCEPT_HZ[1] + 1 - index*width))
    lower = np.floor(bounds[0] / step)*step - 1
    upper = np.ceil(max(bins*width, bounds[1]) / step)*step + 1
    grid = np.arange(lower, upper, step)
    table = np.empty((len(grid), 2*bins, 2))
    window = np.hanning(hop)
    time = 2 * np.pi * np.arange(hop) / sr
    # Bound the temporary FFT allocation even at high sample rates.
    for start in range(0, len(grid), 16):
        phase = (index * width + grid[start:start+16, None]) * time
        waves = np.stack((np.sin(phase), np.cos(phase)), axis=-1)
        spec = np.fft.rfft(waves * window[None, :, None], axis=1)[:, index-1:index-1+bins]
        table[start:start+16] = np.concatenate((spec.real, spec.imag), axis=1)
    # Seed the continuous fit from a bounded grid. The last bin can contain
    # an independent tone even when the nearer neighbour is between bins.
    roots, neighbours = np.meshgrid(np.arange(seed_min, seed_max + .1, .5), np.arange(width, 2.5*width, 2))
    offsets = np.concatenate([np.stack((neighbours.ravel(), np.full(roots.size, far*width), roots.ravel()), axis=1)
                              for far in range(3,min(bins,7))])
    if bins == 7:
        table = _edge_weight(hop,index,bins) @ table
    nodes = np.rint((offsets - grid[0]) / step).astype(int)
    basis, _ = np.linalg.qr(table[nodes].transpose(0, 2, 1, 3).reshape(len(nodes), 2*bins, 6))
    return grid, table, offsets, basis, bounds


def _refine_edge(local, sr, hop, index):
    """Fit three free frequencies with channel-specific amplitudes on the local bins."""
    size = 2 * local.shape[-1]
    grid, table, offsets, basis, (root_min, root_max) = _edge_dictionary(sr, hop, index, local.shape[-1])
    data = np.concatenate((local.real, local.imag), axis=2).transpose(1, 2, 0).astype(float)
    if local.shape[-1] == 7:
        data = _edge_weight(hop,index,7) @ data

    groups = min(local.shape[-1],7)-3
    per_group = len(offsets)//groups
    seeds = []
    for start in range(0,len(data),16):
        projection = np.einsum("tbc,fbi->tfci",data[start:start+16],basis,optimize=True)
        fitted = np.sum(projection**2,axis=(2,3)).reshape(len(projection),groups,per_group)
        seeds.append(fitted.argmax(axis=2)+np.arange(groups)*per_group)
    seed = np.concatenate(seeds).ravel()
    # Refine every far-frequency start before comparing its final evidence.
    data = np.repeat(data,groups,axis=0)
    tones = offsets[seed]
    step = grid[1] - grid[0]
    width = sr / hop
    for iteration in range(5):
        nodes = np.rint((tones - grid[0]) / step).astype(int)
        center = table[nodes]
        slope = (table[nodes+1] - table[nodes-1]) / (2*step)
        bend = (table[nodes+1] + table[nodes-1] - 2*center) / step**2
        delta = (tones - grid[nodes])[:, :, None, None]
        waves = center + delta * (slope + .5*delta*bend)
        design = waves.transpose(0, 2, 1, 3).reshape(len(data), size, 6)
        q, r = np.linalg.qr(design)
        projected = q.transpose(0, 2, 1) @ data
        residual = data - q @ projected
        # A deficient start is rejected. Solve only the full-rank QR systems.
        rank_ok = np.min(abs(np.diagonal(r,axis1=1,axis2=2)),axis=1) > 1e-10*np.linalg.norm(r,axis=(1,2))
        coefficients = np.zeros_like(projected)
        coefficients[rank_ok] = np.linalg.solve(r[rank_ok],projected[rank_ok])
        gains = coefficients.reshape(len(data),3,2,-1)
        deriv = (slope + delta*bend) @ gains
        if iteration == 4:
            break
        # Project out linear gain and phase before updating the frequencies.
        jac = deriv.transpose(0, 2, 3, 1).reshape(len(data), size, -1)
        jac -= q @ (q.transpose(0, 2, 1) @ jac)
        jac = jac.reshape(len(data), -1, 3)
        normal = jac.transpose(0,2,1) @ jac
        rhs = jac.transpose(0,2,1) @ residual.reshape(len(data), -1, 1)
        # The normal matrix squares singular values, including the cutoff.
        update = np.linalg.pinv(normal,rcond=1e-12,hermitian=True) @ rhs
        tones = np.clip(tones + update[..., 0], [.75*width, 2.5*width, root_min],
                        [2.6*width, local.shape[-1]*width, root_max])
    total = np.sum(data**2, axis=(1, 2))
    error = np.sum(residual**2, axis=(1, 2)) / np.maximum(total, 1e-30)
    root = np.sum(projected[:, -2:]**2, axis=(1, 2))
    derivative = deriv.transpose(0,2,3,1).reshape(len(data),size,-1)
    derivative -= q @ (q.transpose(0,2,1) @ derivative)
    # Estimate frequency uncertainty per channel, including the nuisance
    # frequencies. Copied stereo does not provide independent noise samples.
    channel_jac = derivative.reshape(len(data),size,data.shape[2],3).transpose(0,2,1,3)
    information = channel_jac.transpose(0,1,3,2) @ channel_jac
    covariance = np.linalg.pinv(information,rcond=1e-10,hermitian=True)
    channel_total = np.sum(data**2,axis=1)
    channel_error = np.maximum(np.sum(residual**2,axis=1),np.finfo(float).eps*channel_total)
    variance = channel_error/(size-9)
    root_power = np.sum(projected[:, -2:]**2,axis=1)
    relevant = root_power > .01*channel_total
    root_identified = (information @ covariance)[:,:,2,2] >= 1-1e-6
    uncertainty = np.where(root_identified, np.sqrt(np.maximum(covariance[:,:,2,2]*variance,0)), np.inf)
    radius = 3*np.max(np.where(relevant,uncertainty,0),axis=1)
    # Removing the root removes its free frequency and both quadratures.
    n = data.shape[1]*data.shape[2]
    k = 3+6*data.shape[2]
    without = np.maximum(error+root/np.maximum(total,1e-30),np.finfo(float).eps)
    no_root = n*np.log(without)+(k-1-2*data.shape[2])*np.log(n)
    # Avoid overriding the fixed-bin estimate with a poorly resolved fit.
    bounded = ((tones > [.75*width, 2.5*width, root_min])
               & (tones < [2.6*width, local.shape[-1]*width, root_max])).all(axis=1)
    reliable = rank_ok & bounded & (error <= .01) & (root > .01 * total) & relevant.any(axis=1) & np.isfinite(radius)
    bic = n * np.log(np.maximum(error, np.finfo(float).eps)) + k * np.log(n)
    reliable &= no_root-bic >= 6
    scores = np.where(reliable,bic,np.inf).reshape(-1,groups)
    rows = np.arange(len(scores))
    best = scores.argmin(axis=1)
    frequency = index*width+tones[:,2].reshape(-1,groups)
    return frequency[rows,best], scores[rows,best], radius.reshape(-1,groups)[rows,best]


def _edge_in_range(spectrum, power, index, sr, hop):
    """Refine a boundary peak without mixing stereo phases or extending the window."""
    left, center, right = np.log(np.maximum(power[:, index-1:index+2], 1e-30)).T
    curvature = left - 2 * center + right
    offset = np.divide(.5 * (left - right), curvature, out=np.zeros_like(center),
                       where=curvature < -1e-8)
    hz = (index + np.clip(offset, -.5, .5)) * sr / hop
    valid = (hz >= 40) & (hz <= 180)
    near = (np.minimum(abs(hz - 40), abs(hz - 180)) <= 2) | (curvature >= -1e-8)
    # A shared Hann skirt can exceed the edge peak. Use local power to
    # decide which frames need verification, not which fit wins.
    second = power[:, index+2]
    competing = (second > .0001 * power[:, index]) & (second >= power[:, index+3])
    # A third peak can pull the interpolated maximum beyond the near window.
    # Its Hann skirt may add to or cancel the intervening bin.
    joint_candidate = (index != 2) & (np.maximum(second, power[:, index+3]) > .0001 * power[:, index])
    selected = near | competing | joint_candidate
    if selected.any():
        local = spectrum[:, selected]
        precise, best, evidence, radius = _edge_fit(local, sr, hop, index, 0, score=True)
        single = np.isfinite(best)
        for distance in (1, 2):
            estimate, bic, root, extent = _edge_fit(local, sr, hop, index, distance, score=True)
            # Require a two-point improvement over the single-tone model.
            better = np.isfinite(bic) & np.where(single, bic + 2 <= best,
                                                (bic < best) | ((bic == best) & (root > evidence)))
            evidence[better] = root[better]
            precise[better], best[better] = estimate[better], bic[better]
            radius[better] = extent[better]
            single[better] = False
        # A distant peak can bias a finite fit toward the wrong neighbour.
        # Verify the central bins independently and compare only like-sized fits.
        farther = second[selected] < power[selected, index+3]
        reliable = np.isfinite(best)
        if farther.any():
            outer = local[:, farther]
            central, clear = _edge_fit(outer[:, :, :3], sr, hop, index, 0)
            distant, bic, _, extent = _edge_fit(outer, sr, hop, index, 3, score=True)
            use_distant = clear & (bic + 2 <= best[farther]) & np.isfinite(bic)
            fallback = clear & ~reliable[farther]
            precise[farther] = np.where(use_distant, distant, np.where(fallback, central, precise[farther]))
            radius[farther] = np.where(use_distant,extent,np.where(fallback,0,radius[farther]))
            reliable[farther] |= fallback
            best[farther] = np.minimum(best[farther], bic)
        # Cancellation can hide either neighbour. Compare both joint models
        # on the same observations as the single-neighbour fits.
        joint_frames = (index != 2) & (farther | joint_candidate[selected])
        if joint_frames.any():
            outer = local[:, joint_frames]
            score = best[joint_frames]
            for pair in ((1, 3), (2, 3)):
                estimate, joint, _, extent = _edge_fit(outer, sr, hop, index, pair, score=True)
                better = np.isfinite(joint) & (joint + 2 <= score)
                precise[joint_frames] = np.where(better, estimate, precise[joint_frames])
                radius[joint_frames] = np.where(better,extent,radius[joint_frames])
                reliable[joint_frames] |= better
                score[better] = joint[better]
            # Exact on-bin fits need no extra free frequency.
            n = outer.shape[0] * 2 * outer.shape[2]
            reliable[joint_frames] = np.isfinite(score)
            refine = score > n * np.log(1e-9) + (1 + 6 * outer.shape[0]) * np.log(n)
            if refine.any():
                estimate, bic, extent = _refine_edge(outer[:, refine], sr, hop, index)
                better = np.isfinite(bic) & (bic + 2 <= score[refine])
                rows = np.flatnonzero(joint_frames)[refine][better]
                precise[rows] = estimate[better]
                radius[rows] = extent[better]
                reliable[rows] = True
        inside = ((precise-radius >= _EDGE_ACCEPT_HZ[0] - 2e-6)
                  & (precise+radius <= _EDGE_ACCEPT_HZ[1] + 2e-6))
        ordinary = valid[selected] & ~near[selected] & (center[selected] >= right[selected])
        # Keep clear interior peaks outside the boundary search. An unresolved
        # boundary fit cannot start a masking cut.
        if local.shape[-1] == 7:
            ordinary &= hz[selected] < index * sr / hop - 4
        valid[selected] = np.where(reliable, inside, ordinary)
    return valid


def _mask_frames(track, pcm, sr, total_frames, chain, lanes, vocal_db, low=None):
    """Project-aligned 50 ms blocks. Keep stereo energy even for anti-phase sources."""
    hop = max(1, round(sr * .05))
    count = (total_frames + hop - 1) // hop
    bands = np.full((count, 24), -120., dtype=np.float32)
    envelope = np.zeros(count, dtype=np.float32)
    if track.get("muted", track.get("renderMute", False)):
        return bands, envelope
    offset = int(track.get("offsetFrames", 0))
    gain = track_gain_db(track, chain, lanes, vocal_db)
    gains = [node for node in chain if node["type"] == "gain" and node["mode"] != "off"]
    gain_ids = {node["id"] for node in gains}
    controls = [lane for lane in lanes if lane["effectId"] in gain_ids]
    frequencies = np.fft.rfftfreq(hop, 1 / sr)
    bins = np.searchsorted(frequencies, ERB_EDGES_HZ)
    upper = np.searchsorted(frequencies, 180, side="right")
    window = np.hanning(hop).astype(np.float32)
    for start in range(0, count, 128):
        end = min(start + 128, count)
        segment = _preview_track(pcm, offset, start * hop, end * hop)
        if gains:
            local = [{**lane, "_previewOrigin": lane.get("_previewOrigin", 0) + start * hop}
                     for lane in controls]
            segment, _, _ = apply_persisted_chain(segment, sr, gains, local)
        segment = pan_and_gain(segment, gain, float(track.get("pan", 0)))
        blocks = segment.reshape(len(segment), -1, hop)
        envelope[start:end] = np.sqrt(np.mean(blocks ** 2, axis=(0, 2)))
        spectrum = np.fft.rfft(blocks * window, axis=2) / hop
        power = np.mean(abs(spectrum) ** 2, axis=0)
        for i, (a, b) in enumerate(zip(bins, bins[1:])):
            if b > a:
                bands[start:end, i] = 10 * np.log10(power[:, a:b].sum(axis=1) + 1e-12)
        if low is not None:
            # Keep the full ERBs for other pairs. Reject Hann skirts from peaks
            # outside the kick range, including 200 Hz leaking into the last bin.
            lower = np.searchsorted(frequencies, 40)  # ERB edge can round above 40 Hz.
            energy = power[:, lower:upper]
            peaks = (energy >= power[:, lower-1:upper-1]) & (energy >= power[:, lower+1:upper+1])
            for index in (lower, upper - 1):
                candidates = peaks[:, index - lower] & (power[:, index] > 1e-9)
                if index == upper - 1:
                    # Verify a possible 180 Hz component even when a stronger
                    # upper neighbour raises the shared 200 Hz bin above it.
                    candidates |= ((power[:, index] > 1e-9) & (power[:, index] >= power[:, index-1])
                                   & (power[:, index+2] >= power[:, index+3]))
                peaks[:, index - lower] = candidates
                if candidates.any():
                    peaks[candidates, index - lower] = _edge_in_range(
                        spectrum[:, candidates, index-1:index+(6 if index != 2 else 4)], power[candidates], index, sr, hop)
            # Retain the adjacent Hann bins of in-range peaks so existing
            # low-band energy and ERB tie ordering are preserved.
            lobes = peaks.copy()
            lobes[:, 1:] |= peaks[:, :-1]
            lobes[:, :-1] |= peaks[:, 1:]
            energy = energy * lobes
            for i in range(low.shape[1]):
                a = bins[i] - lower if i else 0
                b = min(bins[i + 1], upper) - lower
                low[start:end, i] = 10 * np.log10(energy[:, a:b].sum(axis=1) + 1e-12)
    return bands, envelope


def compute_masking_matrix(
    track_erbs: dict[str, list[float] | np.ndarray],
    track_roles: dict[str, str],
    track_envelopes: dict[str, np.ndarray] | None = None,
) -> list[dict[str, Any]]:
    return _masking_pairs(track_erbs, track_roles, track_envelopes, {}, None)


def _masking_pairs(track_erbs, track_roles, track_envelopes, low, active_frames):
    centers = 0.5 * (ERB_EDGES_HZ[:-1] + ERB_EDGES_HZ[1:])
    findings = []
    if not track_envelopes:
        return findings
    for target, spectrum in track_erbs.items():
        role = track_roles.get(target)
        if role not in {"lead_vocal", "dialog", "narration", "lead_melody", "kick"}:
            continue
        priority = (40, 180) if role == "kick" else (1000, 4000)
        weights = ERB_WEIGHTS * np.where((centers >= priority[0]) & (centers <= priority[1]), 1.5, 1)
        focal = track_envelopes[target] > 10 ** (-45 / 20)
        candidates = []
        for masker, other in track_erbs.items():
            other_role = track_roles.get(masker)
            profile = ROLE_PROFILES.get(other_role, ROLE_PROFILES["other"])
            if masker == target or (role == "kick" and other_role != "bass" and profile["bus"] != "bass"):
                continue
            both = focal & (track_envelopes[masker] > 10 ** (-45 / 20))
            if both.sum() < 20:
                continue
            a, b = np.asarray(spectrum), np.asarray(other)
            floor_a = np.maximum(-90, a.max(axis=-1, keepdims=True) - 55)
            floor_b = np.maximum(-90, b.max(axis=-1, keepdims=True) - 55)
            if role == "kick":
                count = _erb_band(180) + 1
                a = low.get(target, a[..., :count])
                b = low.get(masker, b[..., :count])
            valid = both[:, None] & (a > floor_a) & (b > floor_b)
            coverage = valid.any(axis=1).sum()
            if coverage < 20:
                continue
            weighted = valid * weights[:a.shape[-1]]
            ratio = np.clip((b - a + 3) / 15, 0, 1)
            scores = weighted * ratio
            score = float(scores.sum() / weighted.sum())
            if score < .30:
                continue
            active = valid & (ratio > .30)
            totals = scores.sum(axis=0)
            if role == "kick":
                # Union of ±80 ms onset windows on the 50 ms frame clock.
                # Count sustained overlap once, even across adjacent hits.
                sounding = focal & (a > floor_a).any(axis=-1)
                onsets = sounding & ~np.r_[False, sounding[:-1]]
                near = np.convolve(onsets, np.ones(3), mode="same") > 0
                if (active.sum() <= .35 * valid.sum()
                        or (valid[near].any() and active[near].sum() <= .35 * valid[near].sum())):
                    continue
            band = int(totals.argmax())
            candidates.append({
                "_active": active[:, band].copy(),
                "focalTrack": target, "maskingTrack": masker, "M_ij": round(score, 4),
                "centerHz": round(float(centers[band]), 1), "q": 1.8,
                "confidence": round(float(coverage / focal.sum()), 4),
                "recommendedCutDB": -round(min(profile["autoEqMaxAbsDb"], 3, 1 + 2 * score), 2),
            })
        findings.extend(sorted(candidates, key=lambda f: -f["M_ij"])[:3])
    selected = sorted(findings, key=lambda f: -f["M_ij"])[:24]
    for finding in selected:
        active = finding.pop("_active")
        if active_frames is not None:
            active_frames[finding["focalTrack"], finding["maskingTrack"]] = active
    return selected


def score_mix_candidate(
    mix_pcm: np.ndarray,
    sr: int,
    goals: dict[str, int] | None = None,
    *, _preview: bool = False,
) -> dict[str, float]:
    feats = (_extract_features(mix_pcm, sr, "candidate", _decision_only=True)
             if _preview else analyze_audio(mix_pcm, sr))
    erb = np.asarray(feats["erb24DB"], dtype=np.float64)
    presence = float(np.mean(erb[13:18]))
    mud = float(np.mean(erb[4:7]))
    clarity = float(np.clip(0.5 + (presence - mud + 6.0) / 24.0, 0.0, 1.0))

    std_erb = float(np.std(erb[2:20]))
    spectral_balance = float(np.clip(1.0 - std_erb / 18.0, 0.0, 1.0))

    crest = float(feats.get("crestDB", 10.0))
    dynamics = float(np.clip(1.0 - abs(crest - 11.0) / 12.0, 0.0, 1.0))

    corr = float(feats.get("correlation", 1.0))
    mono_loss = float(feats.get("monoLossDB", 0.0))
    stereo = float(np.clip(0.5 * ((corr + 1.0) * 0.5) + 0.5 * (1.0 - mono_loss / 6.0), 0.0, 1.0))

    intent_fit = 0.85
    if goals:
        vocal_target = (goals.get("vocal", 50) - 50) / 50.0
        intent_fit = float(np.clip(0.8 + 0.15 * vocal_target * (clarity - 0.5), 0.0, 1.0))
        fits = [intent_fit]
        measurements = {
            "bass": float(np.clip(0.5 + (np.mean(erb[:5]) - np.mean(erb[8:16])) / 24, 0, 1)),
            "space": float(np.clip((1 - corr) / 2, 0, 1)),
            "punch": float(np.clip(crest / 24, 0, 1)),
        }
        for name, actual in measurements.items():
            if goals.get(name, 50) != 50:
                fits.append(1 - abs(float(goals[name]) / 100 - actual))
        intent_fit = float(np.clip(np.mean(fits), 0, 1))

    total = 0.30 * clarity + 0.25 * spectral_balance + 0.20 * dynamics + 0.15 * stereo + 0.10 * intent_fit
    return {
        "total": round(total, 4),
        "clarity": round(clarity, 4),
        "spectralBalance": round(spectral_balance, 4),
        "dynamics": round(dynamics, 4),
        "stereo": round(stereo, 4),
        "intentFit": round(intent_fit, 4),
    }


def _preview_track(pcm: np.ndarray, offset: int, start: int, end: int) -> np.ndarray:
    """Place a decoded track on the preview clock, with silence outside its extent."""
    first = max(start, offset)
    last = min(end, offset + pcm.shape[1])
    window = np.zeros((pcm.shape[0], end - start), dtype=pcm.dtype)
    if first < last:
        window[:, first-start:last-start] = pcm[:, first-offset:last-offset]
    return window


def _mix_headroom(pcm: np.ndarray, peak: float) -> np.ndarray:
    return (pcm * (0.89 / peak)).astype(np.float32) if peak > 0.89 else pcm


def _preview_fader_mix(tracks, sr, buses, effects, edges, lanes, start, length):
    """Scan the unscaled dry graph in project time, retaining just the requested PCM."""
    if not tracks:
        raise ValueError("mix.noAudioInRegion")
    frames = max(tr["pcm"].shape[1] + int(tr.get("offsetFrames", 0)) for tr in tracks)
    output = np.zeros((2, length), dtype=np.float32)
    peak = 0.0
    trace = []
    for pos in range(0, frames, 65536):
        stop = min(frames, pos + 65536)
        block_tracks = []
        for track in tracks:
            window = _preview_track(track["pcm"], int(track.get("offsetFrames", 0)), pos, stop)
            block_tracks.append({**track, "pcm": window, "offsetFrames": 0})
        block_lanes = [{**lane, "_previewOrigin": pos} for lane in lanes]
        chunk, _, trace = render_processing_graph(block_tracks, sr, buses, effects, edges, block_lanes)
        peak = max(peak, float(np.max(np.abs(chunk))))
        left, right = max(start, pos), min(start + length, stop)
        if left < right:
            output[:, left-start:right-start] = chunk[:, left-pos:right-pos]
    return _mix_headroom(output, peak), 0, trace


_EQ_AMOUNT = {"dynamic_eq": "dynamic_eq.range", "parametric_eq": "parametric_eq.gain"}


def _eq_charge(kind, params):
    p = clamp_params(kind, params)
    band = _erb_band(p[kind + ".frequency"])
    if kind == "parametric_eq" and (not p["parametric_eq.bandEnabled"] or
            p["parametric_eq.filterType"] not in ("bell", "low_shelf", "high_shelf", "peaking", "lowshelf", "highshelf")):
        return band, 0.
    return band, abs(p[_EQ_AMOUNT[kind]])


def _eq_budget(controls, actions, lanes, cap, frames, sr, permissions=None):
    """Reserve persisted EQ first, then resonance and static corrections, then masking."""
    hop = max(1, round(sr * .05))
    eq_ids = {n["id"] for n in controls if n["type"] in _EQ_AMOUNT and n["mode"] != "off"}
    automated = any(l["effectId"] in eq_ids and l.get("mode") != "off" and l.get("points") for l in lanes)
    # Renderer automation stays local to each node. Only the reservations
    # travel backwards through Timing to the source where masking runs.
    lengths = [frames]
    clocks = {None: 0}
    segments = []
    length = frames
    for node in controls:
        if node["id"] in eq_ids:
            clocks[node["id"]] = len(segments)
        if automated and node["type"] == "timing" and node["mode"] != "off" and (permissions or {}).get("timing"):
            params, _, active = resolve_parameters(node, actions, lanes)
            segment = timing_segment(length, timing_parameters(params, active, length, sr), permissions)
            if segment:
                start, end, size, _ = segment
                segments.append((start, end, size))
                length += size - (end - start)
                lengths.append(length)

    intervals = {}
    for clock in set(clocks.values()):
        length = lengths[clock]
        starts = np.arange(0, length, BLOCK_SIZE) if automated else np.array([0])
        limits = np.stack((np.maximum(0, starts - CROSSFADE), np.r_[starts[1:], length]))
        for start, end, size in reversed(segments[:clock]):
            # Invert the piecewise-linear map at both endpoints. Keep fractional
            # positions through the entire chain, including the shifted tail.
            within = np.clip(limits - start, 0, size)
            limits = limits - within + within * (end - start) / size
        np.clip(limits, 0, frames, out=limits)
        intervals[clock] = np.floor(limits[0]).astype(int), np.ceil(limits[1]).astype(int)

    edges = np.unique(np.concatenate([part for pair in intervals.values() for part in pair]))
    remaining = np.full((len(ERB_EDGES_HZ) - 1, len(edges) - 1), cap, float)
    # A source slice may be covered by multiple blocks of one node during
    # a crossfade. Retain each membership, then charge the maximum only once.
    membership = {}
    for clock, (left, right) in intervals.items():
        first, stop = np.searchsorted(edges, [left, right])
        counts = stop - first
        blocks = np.repeat(np.arange(len(first)), counts)
        offsets = np.cumsum(counts) - counts
        times = np.arange(len(blocks)) + (first - offsets)[blocks]
        membership[clock] = blocks, times

    def slots(identity, bands):
        blocks, times = membership[clocks[identity]]
        return bands[blocks], times, blocks

    def charges(identity, kind, params, active):
        length = lengths[clocks[identity]]
        if active:
            pairs = [_eq_charge(kind, block) for _, _, _, block in automation_blocks(params, active, length, sr)]
            return tuple(map(np.asarray, zip(*pairs)))
        band, db = _eq_charge(kind, params)
        count = (length + BLOCK_SIZE - 1) // BLOCK_SIZE if automated else 1
        return np.full(count, band), np.full(count, db)

    # A proposal can feed several nodes, each with different frequency locks.
    uses = [[] for _ in actions]
    represented = {node["type"] for node in controls}
    for index, action in enumerate(actions):
        if action["effect"] in _EQ_AMOUNT and action["effect"] not in represented:
            uses[index].append((None, action["params"], []))

    for node in controls:
        kind = node["type"]
        if kind not in _EQ_AMOUNT or node["mode"] == "off":
            continue
        params, bands, active = resolve_parameters(node, actions, lanes)
        matching = [i for i, a in enumerate(actions) if a["effect"] == kind and node["mode"] == "auto"]
        key = _EQ_AMOUNT[kind]
        if node["mode"] == "auto" and not (params or bands or active):
            continue
        stored = len(node["params"].get("bands", []))
        for i, item in enumerate(bands):
            if i >= stored and key not in node.get("paramLocks", ()):
                uses[matching[i - stored]].append((node["id"], item, []))
            else:
                band, db = _eq_charge(kind, item)
                remaining[band] -= db
        if bands and not active:
            continue
        if (kind == "dynamic_eq" and matching and key not in node.get("paramLocks", ())
                and not any(lane["targetParam"] == key for lane in active)):
            uses[matching[-1]].append((node["id"], params, active))
        elif active:
            # Overlapping blocks belong to one node. Reserve its peak once per frame.
            peak = np.zeros_like(remaining)
            bands, db = charges(node["id"], kind, params, active)
            if kind == "dynamic_eq" and matching and any(l["targetParam"] == key for l in active):
                # The user lane wins over the proposal. Report the peak sampled
                # by the renderer without replacing the lane or its points.
                actions[matching[-1]].setdefault("rangePeaks", {})[node["id"]] = float(db.max())
            band, times, part = slots(node["id"], bands)
            np.maximum.at(peak, (band, times), db[part])
            remaining -= peak
        else:
            band, db = _eq_charge(kind, params)
            remaining[band] -= db

    np.maximum(remaining, 0, out=remaining)
    resonance = np.zeros_like(remaining, dtype=bool)
    for kind, key in _EQ_AMOUNT.items():
        for action, nodes in zip(actions, uses):
            if action["effect"] != kind or key not in action["params"] or not nodes:
                continue
            value = action["params"][key]
            counts = np.zeros_like(remaining, dtype=np.int32)
            consumers = []
            for identity, params, active in nodes:
                bands, db = charges(identity, kind, params, active)
                if not db.any():
                    continue
                occupied = np.zeros_like(resonance)
                band, times, part = slots(identity, bands)
                np.logical_or.at(occupied, (band, times), db[part] > 0)
                counts += occupied
                consumers.append((identity, bands, db))
            # Compute all shares before charging any node. A node that appears
            # on both sides of a crossfade uses its largest amount only once.
            share = remaining / np.maximum(counts, 1)
            for identity, bands, db in consumers:
                amount = np.minimum(abs(value), db)
                band, times, part = slots(identity, bands)
                np.minimum.at(amount, part, share[band, times])
                action.setdefault("eqAmounts", {})[identity] = (key, np.copysign(amount, value))
                peak = np.zeros_like(remaining)
                np.maximum.at(peak, (band, times), amount[part])
                remaining -= peak
                if kind == "dynamic_eq":
                    resonance |= peak > 0

    # Masking is evaluated every 50 ms. Reserve the most restrictive interval
    # intersecting that frame, including a resonance that starts mid-frame.
    remaining[resonance] = 0
    frame_count = (frames + hop - 1) // hop
    if not automated:
        return np.broadcast_to(remaining, (len(remaining), frame_count))
    boundaries = np.union1d(edges[edges < frames], np.r_[np.arange(0, frames, hop), frames])
    indices = np.searchsorted(edges, boundaries[:-1], side="right") - 1
    return np.minimum.reduceat(remaining[:, indices], np.flatnonzero(boundaries[:-1] % hop == 0), axis=1)


def mix_tracks(
    tracks: list[dict[str, Any]],
    sr: int,
    quality_mode: str = "Smart",
    goals: dict[str, int] | None = None,
    *, buses: list[dict[str, Any]] | None = None,
    effects: list[dict[str, Any]] | None = None,
    edges: list[dict[str, Any]] | None = None,
    automation: list[dict[str, Any]] | None = None,
    intensity: float = 50,
    plugin_sources: dict[str, dict[str, str]] | None = None,
    effective_plugin_auto_enabled: bool = True,
    _preview: bool = False,
) -> dict[str, Any]:
    """Mix multitrack stems with canonical DSP keys, restorative decision plan, masking cuts, PDC & bounded optimizer."""
    if not tracks:
        raise ValueError("mix.noAudioInRegion")

    expected_frames = max(int(np.asarray(tr["pcm"]).shape[-1]) + int(tr.get("offsetFrames", 0)) for tr in tracks)
    if expected_frames <= 0:
        raise ValueError("mix.noAudioInRegion")

    budget_map = {"Fast": 1, "Smart": 6, "Pro": 10, "Professional": 10}
    max_candidates = budget_map.get(quality_mode, 6)

    graph_tracks = []
    graph_effects = list(effects or [])
    for index, track in enumerate(tracks):
        owned = track.get("effects", [])
        if effects is None:
            graph_effects.extend(owned)
        graph_tracks.append({**track, "id":str(track.get("id", f"track_{index}")),
                             "groupBusId":track.get("groupBusId", "__mix_output"),
                             "effectIds":track.get("effectIds", [effect["id"] for effect in owned])})
    requested_db = float(np.clip(((goals or {}).get("vocal", 50) - 50) * .06, -3, 3))
    by_effect = {effect["id"]: effect for effect in graph_effects}
    chains = {tr["id"]: [by_effect[key] for key in tr["effectIds"]] for tr in graph_tracks}
    track_erbs: dict[str, np.ndarray] = {}
    track_roles: dict[str, str] = {}
    track_envelopes: dict[str, np.ndarray] = {}
    low = {}
    track_plans: dict[str, list[dict[str, Any]]] = {}
    for tr in graph_tracks:
        tid = tr["id"]
        pcm = np.asarray(tr["pcm"], dtype=np.float32)
        if pcm.ndim == 1:
            pcm = pcm[None, :]
        feats = (_extract_features(pcm, sr, "track", _decision_only=True)
                 if _preview else analyze_audio(pcm, sr))
        role = str(tr.get("role", "other"))
        track_roles[tid] = role
        if role in ("kick", "bass") or ROLE_PROFILES.get(role, {}).get("bus") == "bass":
            hop = max(1, round(sr * .05))
            low[tid] = np.full(((expected_frames + hop - 1) // hop, _erb_band(180) + 1), -120., np.float32)
        track_erbs[tid], track_envelopes[tid] = _mask_frames(
            tr, pcm, sr, expected_frames, chains[tid], automation or [], requested_db, low.get(tid))
        plan = detect_issues_and_plan(tid, role, feats, intensity=intensity, permissions=tr.get("permissions"))
        track_plans[tid] = plan.get("actions", [])

    active_frames = {}
    masking_findings = _masking_pairs(track_erbs, track_roles, track_envelopes, low, active_frames)
    mask_cuts: dict[str, list[dict[str, Any]]] = {}
    for f in masking_findings:
        mask_cuts.setdefault(f["maskingTrack"], []).append(f)

    graph_buses = buses if buses is not None else [{"id":"__mix_output", "type":"master", "parentBusId":None,
                                                  "gainDb":0, "pan":0, "effectIds":[]}]
    proposals = {identity:list(actions) for identity, actions in track_plans.items()}
    # Use the existing graph proposal path: manual/off modes and parameter locks
    # take precedence, and a represented effect is never added a second time.
    masters = [bus for bus in graph_buses if bus.get("type") == "master"]
    is_mono_centered = all(
        (np.asarray(tr["pcm"]).ndim == 1)
        or (np.asarray(tr["pcm"]).shape[0] < 2)
        or (float(np.max(np.abs(np.asarray(tr["pcm"])[0] - np.asarray(tr["pcm"])[1]))) < 1e-4)
        for tr in tracks
    ) and all(abs(float(tr.get("pan", 0.0))) < 1e-4 for tr in tracks)
    if goals and masters and intensity > 0:
        target = str(masters[0]["id"])
        for goal in ("bass", "space", "punch"):
            delta = float(np.clip((float(goals.get(goal, 50)) - 50) / 50, -1, 1))
            if abs(delta) < 1e-6:
                continue
            effect, params = {
                "bass": ("parametric_eq", {"parametric_eq.frequency": 120, "parametric_eq.gain": 1.5 * delta, "parametric_eq.q": 0.7, "parametric_eq.filterType": "low_shelf"}),
                "space": ("stereo", {"stereo.width": 100 + 20 * delta}),
                "punch": ("transient", {"transient.attack": 20 * delta, "transient.sustain": -5 * delta}),
            }[goal]
            proposals.setdefault(target, []).append({"effect": effect, "params": params, "origin": "explicit_goal"})
            if goal == "space" and delta > 0 and is_mono_centered:
                proposals.setdefault(target, []).append({
                    "effect": "reverb",
                    "params": {
                        "reverb.dryWet": round(min(22.0, 14.0 * delta), 3),
                        "reverb.decay": 1.2,
                        "reverb.preDelay": 18.0,
                        "reverb.highPass": 250.0,
                        "reverb.lowPass": 8000.0,
                    },
                    "origin": "explicit_goal",
                })
    for track in graph_tracks:
        identity = track["id"]
        controls = chains[identity]
        protected = {effect["type"] for effect in controls if effect["mode"] != "auto" or effect.get("paramLocks")}
        cap = ROLE_PROFILES.get(track_roles[identity], ROLE_PROFILES["other"])["autoEqMaxAbsDb"]
        remaining = _eq_budget(controls, proposals[identity], automation or [], cap, expected_frames, sr,
                               track.get("permissions"))
        blocked = intensity <= 0 or protected.intersection({"parametric_eq", "dynamic_eq", "sidechain", "spectral_masking"})
        for cut in mask_cuts.get(identity, []):
            band = _erb_band(cut["centerHz"])
            active = active_frames[cut["focalTrack"], identity]
            requested = -cut["recommendedCutDB"]
            cut["recommendedCutDB"] = 0.
            if blocked or not active.any():
                continue
            cuts = np.minimum(requested, remaining[band])
            amount = float(cuts[active].max())
            if amount <= 0:
                continue
            cut["recommendedCutDB"] = -amount
            action = {"effect": "parametric_eq", "maskFrames": active, "params": {
                "parametric_eq.frequency": cut["centerHz"], "parametric_eq.gain": -amount,
                "parametric_eq.q": cut["q"], "parametric_eq.filterType": "bell"}}
            if np.any(cuts != amount):
                # Keep the existing attack/release gate for a fully reserved band.
                # Only a change between nonzero levels needs different biquads.
                available = cuts > 0
                if not available.all():
                    action["maskLimit"] = available.astype(np.float32)
                    action["maskFrames"] = active & available
                if np.any(cuts[available] != amount):
                    # During release, extra headroom cannot amplify the last hit.
                    last = np.maximum.accumulate(np.where(active & available, np.arange(len(cuts)), 0))
                    local = np.minimum(cuts, cuts[last])
                    local[~available] = cuts[last[~available]]
                    action["maskCuts"] = local
            proposals[identity].append(action)
            blocked = True  # One correction per masker, even with multiple focal tracks.

    def render_candidate(vocal_boost_db: float, bus_comp_db: float) -> tuple[np.ndarray, int, list[dict[str, Any]]]:
        if (_preview and not vocal_boost_db and quality_mode == "Fast" and not any(proposals.values())
                and all(node["type"] == "gain" or node["mode"] == "off" for node in graph_effects)):
            return _preview_fader_mix(graph_tracks, sr, graph_buses, graph_effects,
                                      edges or [], automation or [], 0, expected_frames)
        summed, latency, trace = render_processing_graph(graph_tracks, sr, graph_buses, graph_effects,
                                                        edges or [], automation or [], proposals, vocal_boost_db,
                                                        plugin_sources=plugin_sources,
                                                        effective_plugin_auto_enabled=effective_plugin_auto_enabled)
        summed = _mix_headroom(summed, float(np.max(np.abs(summed))))
        if bus_comp_db > 0:
            summed, delay = apply_effect("compressor", summed, sr, {
                "compressor.threshold":-16, "compressor.ratio":2, "compressor.makeup":bus_comp_db})
            latency += delay
        return summed, latency, trace

    # Vocal intent is fixed across candidates. Never search offsets that undo it.
    bus_candidates = [0.0, 0.5, 1.0, 1.5][:max_candidates]

    best_score = -1.0
    best_breakdown: dict[str, float] = {}
    best_pcm: np.ndarray | None = None
    best_lat = 0
    best_trace: list[dict[str, Any]] = []
    evaluated = 0
    prev_score = None

    for b_comp in bus_candidates:
        cand_pcm, cand_lat, trace = render_candidate(requested_db, b_comp)
        sc = score_mix_candidate(cand_pcm, sr, goals=goals, _preview=_preview)
        evaluated += 1
        if sc["total"] > best_score:
            best_score = sc["total"]
            best_breakdown = sc
            best_pcm = cand_pcm
            best_lat = cand_lat
            best_trace = trace
        if prev_score is not None and evaluated >= 2 and abs(sc["total"] - prev_score) < 0.015 and quality_mode != "Fast":
            break
        prev_score = sc["total"]

    assert best_pcm is not None
    return {
        "pcm": best_pcm,
        "sampleRate": sr,
        "latencySamples": best_lat,
        "qualityMode": quality_mode,
        "candidatesEvaluated": evaluated,
        "score": best_breakdown,
        "maskingFindings": masking_findings,
        "appliedEffects": best_trace,
    }
