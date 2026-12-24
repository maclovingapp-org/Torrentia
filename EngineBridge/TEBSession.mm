#import "TEBSession.h"
#import "Internal/TEBConversions.hpp"

#include <libtorrent/alert_types.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/session_stats.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/ip_filter.hpp>
#include <libtorrent/mmap_disk_io.hpp>
#include <libtorrent/posix_disk_io.hpp>
#include <libtorrent/pread_disk_io.hpp>
#include <libtorrent/error_code.hpp>

#include <atomic>
#include <mutex>
#include <thread>
#include <unordered_map>

namespace lt = libtorrent;
using teb::str;
using teb::cxx;

namespace {

/// All C++ state lives here, owned by a shared_ptr so the alert thread never touches a
/// deallocated Objective-C object. The Objective-C wrapper only forwards calls.
struct SessionCore {
    std::unique_ptr<lt::session> session;
    std::mutex tableMutex;                                         // guards the two maps below
    std::unordered_map<std::string, lt::torrent_handle> handles;   // torrent ID → handle
    std::unordered_map<std::string, std::string> hashToID;         // v1/v2 hex → torrent ID
    std::mutex handlerMutex;
    TEBEventHandler handler = nil;
    std::thread pump;
    std::atomic<bool> stopping{false};
    std::atomic<bool> stopped{false};
    std::vector<std::pair<std::string, int>> counters;             // reported metric name → index

    // MARK: ID bookkeeping

    void registerTorrent(std::string const &id, lt::torrent_handle const &h, lt::info_hash_t const &ih) {
        std::lock_guard<std::mutex> lock(tableMutex);
        handles[id] = h;
        hashToID[id] = id;
        if (ih.has_v1()) hashToID[teb::hex(ih.v1)] = id;
        if (ih.has_v2()) hashToID[teb::hex(ih.v2)] = id;
    }

    void addHashes(lt::info_hash_t const &ih) {
        std::lock_guard<std::mutex> lock(tableMutex);
        std::string id = resolveLocked(ih);
        if (id.empty()) return;
        if (ih.has_v1()) hashToID[teb::hex(ih.v1)] = id;
        if (ih.has_v2()) hashToID[teb::hex(ih.v2)] = id;
    }

    std::string resolveLocked(lt::info_hash_t const &ih) {
        if (ih.has_v1()) {
            auto it = hashToID.find(teb::hex(ih.v1));
            if (it != hashToID.end()) return it->second;
        }
        if (ih.has_v2()) {
            auto it = hashToID.find(teb::hex(ih.v2));
            if (it != hashToID.end()) return it->second;
        }
        return teb::idFor(ih);
    }

    std::string resolve(lt::info_hash_t const &ih) {
        std::lock_guard<std::mutex> lock(tableMutex);
        return resolveLocked(ih);
    }

    void forget(lt::info_hash_t const &ih) {
        std::lock_guard<std::mutex> lock(tableMutex);
        std::string id = resolveLocked(ih);
        for (auto it = hashToID.begin(); it != hashToID.end();) {
            if (it->second == id) it = hashToID.erase(it); else ++it;
        }
        handles.erase(id);
    }

    lt::torrent_handle handle(NSString *torrentID) {
        if (!torrentID) return {};
        std::lock_guard<std::mutex> lock(tableMutex);
        auto it = handles.find(cxx(torrentID));
        return it == handles.end() ? lt::torrent_handle() : it->second;
    }

    // MARK: Alerts → events

    TEBEvent *event(TEBEventType type, std::string const &torrentID = {}) {
        TEBEvent *e = [[TEBEvent alloc] initInternal];
        e.type = type;
        if (!torrentID.empty()) e.torrentID = str(torrentID);
        return e;
    }

    std::string torrentIDFor(lt::torrent_alert const *ta) { return resolve(ta->handle.info_hashes()); }

    TEBEvent *convert(lt::alert *a) {
        using namespace lt;
        if (auto *su = alert_cast<state_update_alert>(a)) {
            NSMutableArray<TEBTorrentStatus *> *statuses = [NSMutableArray arrayWithCapacity:su->status.size()];
            for (auto const &st : su->status) [statuses addObject:teb::makeStatus(st, resolve(st.info_hashes))];
            TEBEvent *e = event(TEBEventTypeStateUpdate);
            e.statuses = statuses;
            return e;
        }
        if (auto *ss = alert_cast<session_stats_alert>(a)) {
            auto values = ss->counters();
            NSMutableDictionary<NSString *, NSNumber *> *dict = [NSMutableDictionary dictionaryWithCapacity:counters.size()];
            for (auto const &[name, index] : counters) {
                if (index >= 0 && index < static_cast<int>(values.size())) dict[str(name)] = @(values[index]);
            }
            TEBEvent *e = event(TEBEventTypeSessionStats);
            e.counters = dict;
            return e;
        }
        if (auto *at = alert_cast<add_torrent_alert>(a)) {
            std::string id = at->params.ti ? teb::idFor(at->params.ti->info_hashes()) : teb::idFor(at->params.info_hashes);
            TEBEvent *e = event(TEBEventTypeTorrentAdded, id);
            if (at->error) { e.message = str(at->error.message()); e.number = at->error.value(); }
            return e;
        }
        if (auto *rm = alert_cast<torrent_removed_alert>(a)) {
            std::string id = resolve(rm->info_hashes);
            forget(rm->info_hashes);
            return event(TEBEventTypeTorrentRemoved, id);
        }
        if (auto *del = alert_cast<torrent_deleted_alert>(a)) return event(TEBEventTypeTorrentDeleted, teb::idFor(del->info_hashes));
        if (auto *df = alert_cast<torrent_delete_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeTorrentDeleteFailed, teb::idFor(df->info_hashes));
            e.message = str(df->error.message());
            return e;
        }
        if (auto *sr = alert_cast<save_resume_data_alert>(a)) {
            std::vector<char> buf = write_resume_data_buf(sr->params);
            TEBEvent *e = event(TEBEventTypeResumeDataSaved, torrentIDFor(sr));
            e.data = [NSData dataWithBytes:buf.data() length:buf.size()];
            return e;
        }
        if (auto *sf = alert_cast<save_resume_data_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeResumeDataFailed, torrentIDFor(sf));
            e.message = str(sf->error.message());
            e.number = (sf->error == lt::errors::resume_data_not_modified) ? 1 : 0;
            return e;
        }
        if (auto *mr = alert_cast<metadata_received_alert>(a)) {
            addHashes(mr->handle.info_hashes());
            return event(TEBEventTypeMetadataReceived, torrentIDFor(mr));
        }
        if (auto *mf = alert_cast<metadata_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeMetadataFailed, torrentIDFor(mf));
            e.message = str(mf->error.message());
            return e;
        }
        if (auto *tf = alert_cast<torrent_finished_alert>(a)) return event(TEBEventTypeTorrentFinished, torrentIDFor(tf));
        if (auto *tp = alert_cast<torrent_paused_alert>(a)) return event(TEBEventTypeTorrentPaused, torrentIDFor(tp));
        if (auto *tr = alert_cast<torrent_resumed_alert>(a)) return event(TEBEventTypeTorrentResumed, torrentIDFor(tr));
        if (auto *tc = alert_cast<torrent_checked_alert>(a)) return event(TEBEventTypeTorrentChecked, torrentIDFor(tc));
        if (auto *sm = alert_cast<storage_moved_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeStorageMoved, torrentIDFor(sm));
            e.detail = str(sm->storage_path());
            return e;
        }
        if (auto *smf = alert_cast<storage_moved_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeStorageMoveFailed, torrentIDFor(smf));
            e.message = str(smf->error.message());
            e.detail = str(smf->file_path());
            return e;
        }
        if (auto *fr = alert_cast<file_renamed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeFileRenamed, torrentIDFor(fr));
            e.number = static_cast<int>(fr->index);
            e.detail = str(fr->new_name());
            return e;
        }
        if (auto *frf = alert_cast<file_rename_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeFileRenameFailed, torrentIDFor(frf));
            e.number = static_cast<int>(frf->index);
            e.message = str(frf->error.message());
            return e;
        }
        if (auto *fc = alert_cast<file_completed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeFileCompleted, torrentIDFor(fc));
            e.number = static_cast<int>(fc->index);
            return e;
        }
        if (auto *fe = alert_cast<file_error_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeFileError, torrentIDFor(fe));
            e.message = str(fe->error.message());
            e.detail = str(fe->filename());
            e.number = fe->error.value();
            return e;
        }
        if (auto *te = alert_cast<torrent_error_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeTorrentError, torrentIDFor(te));
            e.message = str(te->error.message());
            e.detail = str(te->filename());
            e.number = te->error.value();
            return e;
        }
        if (auto *fr = alert_cast<fastresume_rejected_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeFastResumeRejected, torrentIDFor(fr));
            e.message = str(fr->error.message());
            e.detail = str(fr->file_path());
            return e;
        }
        if (auto *te = alert_cast<tracker_error_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeTrackerError, torrentIDFor(te));
            std::string msg = te->failure_reason();
            e.message = str(msg.empty() ? te->error.message() : msg);
            e.detail = str(te->tracker_url());
            e.number = te->times_in_row;
            return e;
        }
        if (auto *tw = alert_cast<tracker_warning_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeTrackerWarning, torrentIDFor(tw));
            e.message = str(tw->warning_message());
            e.detail = str(tw->tracker_url());
            return e;
        }
        if (auto *rep = alert_cast<tracker_reply_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeTrackerReply, torrentIDFor(rep));
            e.detail = str(rep->tracker_url());
            e.number = rep->num_peers;
            return e;
        }
        if (auto *hf = alert_cast<hash_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeHashFailed, torrentIDFor(hf));
            e.number = static_cast<int>(hf->piece_index);
            return e;
        }
        if (auto *ls = alert_cast<listen_succeeded_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeListenSucceeded);
            e.detail = str(ls->address.to_string());
            e.message = ls->socket_type == lt::socket_type_t::utp ? @"uTP" : @"TCP";
            e.number = ls->port;
            return e;
        }
        if (auto *lf = alert_cast<listen_failed_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeListenFailed);
            e.message = str(lf->error.message());
            e.detail = str(lf->listen_interface());
            e.number = lf->port;
            return e;
        }
        if (auto *pm = alert_cast<portmap_alert>(a)) {
            TEBEvent *e = event(TEBEventTypePortMapped);
            e.number = pm->external_port;
            e.detail = pm->map_transport == lt::portmap_transport::upnp ? @"UPnP" : @"NAT-PMP";
            e.message = pm->map_protocol == lt::portmap_protocol::tcp ? @"TCP" : @"UDP";
            return e;
        }
        if (auto *pe = alert_cast<portmap_error_alert>(a)) {
            TEBEvent *e = event(TEBEventTypePortMapFailed);
            e.message = str(pe->error.message());
            e.detail = pe->map_transport == lt::portmap_transport::upnp ? @"UPnP" : @"NAT-PMP";
            return e;
        }
        if (auto *ex = alert_cast<external_ip_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeExternalAddress);
            e.detail = str(ex->external_address.to_string());
            return e;
        }
        if (auto *pa = alert_cast<performance_alert>(a)) {
            TEBEvent *e = event(TEBEventTypePerformanceWarning, torrentIDFor(pa));
            e.message = str(pa->message());
            return e;
        }
        if (auto *se = alert_cast<session_error_alert>(a)) {
            TEBEvent *e = event(TEBEventTypeSessionError);
            e.message = str(se->error.message());
            return e;
        }
        if (alert_cast<alerts_dropped_alert>(a)) return event(TEBEventTypeAlertsDropped);
        return nil;
    }

    void pumpLoop() {
        pthread_setname_np("com.macloving.torrentia.engine.alerts");
        std::vector<lt::alert *> alerts;
        while (!stopping.load()) {
            if (!session->wait_for_alert(lt::milliseconds(250))) continue;
            alerts.clear();
            session->pop_alerts(&alerts);
            @autoreleasepool {
                NSMutableArray<TEBEvent *> *events = [NSMutableArray arrayWithCapacity:alerts.size()];
                for (lt::alert *a : alerts) {
                    // Alerts are only valid until the next pop_alerts(); convert them now.
                    if (TEBEvent *e = convert(a)) [events addObject:e];
                }
                TEBEventHandler h = nil;
                {
                    std::lock_guard<std::mutex> lock(handlerMutex);
                    h = handler;
                }
                if (h && events.count > 0 && !stopping.load()) h(events);
            }
        }
    }
};

lt::settings_pack packFromDictionary(NSDictionary<NSString *, id> *settings, NSMutableArray<NSString *> *unknown) {
    lt::settings_pack pack;
    for (NSString *key in settings) {
        id value = settings[key];
        int idx = lt::setting_by_name(cxx(key));
        if (idx < 0) { [unknown addObject:key]; continue; }
        switch (idx & lt::settings_pack::type_mask) {
            case lt::settings_pack::string_type_base:
                pack.set_str(idx, [value isKindOfClass:NSString.class] ? cxx(value) : cxx([value description]));
                break;
            case lt::settings_pack::int_type_base:
                pack.set_int(idx, [value respondsToSelector:@selector(intValue)] ? [value intValue] : 0);
                break;
            case lt::settings_pack::bool_type_base:
                pack.set_bool(idx, [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : false);
                break;
            default:
                [unknown addObject:key];
        }
    }
    return pack;
}

lt::alert_category_t alertMask() {
    using namespace lt;
    return alert_category::error | alert_category::status | alert_category::storage
        | alert_category::tracker | alert_category::port_mapping | alert_category::performance_warning
        | alert_category::file_progress | alert_category::ip_block;
}

std::vector<std::string> const &reportedCounterNamesVector() {
    static std::vector<std::string> const names = {
        "net.recv_payload_bytes", "net.sent_payload_bytes", "net.recv_bytes", "net.sent_bytes",
        "net.recv_ip_overhead_bytes", "net.sent_ip_overhead_bytes", "net.has_incoming_connections",
        "dht.dht_nodes", "peer.num_peers_connected", "peer.incoming_connections",
        "ses.num_downloading_torrents", "ses.num_seeding_torrents", "ses.num_checking_torrents",
        "ses.num_error_torrents", "ses.num_queued_download_torrents", "ses.num_queued_seeding_torrents",
        "ses.num_stopped_torrents", "disk.queued_disk_bytes", "net.limiter_down_queue", "net.limiter_up_queue",
    };
    return names;
}

lt::status_flags_t const kListStatusFlags = lt::torrent_handle::query_name | lt::torrent_handle::query_save_path
    | lt::torrent_handle::query_torrent_file;

} // namespace

@implementation TEBSession {
    std::shared_ptr<SessionCore> _core;
}

- (instancetype)initWithSettings:(NSDictionary<NSString *, id> *)settings
                    sessionState:(NSData *)sessionState
                     diskBackend:(TEBDiskBackend)diskBackend
                           error:(NSError **)error {
    if (!(self = [super init])) return nil;
    _core = std::make_shared<SessionCore>();
    try {
        lt::session_params params;
        if (sessionState.length > 0) {
            try {
                params = lt::read_session_params({static_cast<char const *>(sessionState.bytes), static_cast<std::ptrdiff_t>(sessionState.length)},
                                                 lt::session_handle::save_dht_state);
            } catch (...) {
                params = lt::session_params();   // damaged state: start with an empty DHT table
            }
        }
        NSMutableArray<NSString *> *unknown = [NSMutableArray array];
        params.settings = packFromDictionary(settings, unknown);
        params.settings.set_int(lt::settings_pack::alert_mask, alertMask());
        params.settings.set_int(lt::settings_pack::alert_queue_size, 8000);
        switch (diskBackend) {
            case TEBDiskBackendMmap: params.disk_io_constructor = lt::mmap_disk_io_constructor; break;
            case TEBDiskBackendPosix: params.disk_io_constructor = lt::posix_disk_io_constructor; break;
            case TEBDiskBackendPread: default: params.disk_io_constructor = lt::pread_disk_io_constructor; break;
        }
        _core->session = std::make_unique<lt::session>(std::move(params));
        for (auto const &name : reportedCounterNamesVector()) {
            _core->counters.emplace_back(name, lt::find_metric_idx(name));
        }
    } catch (std::exception const &ex) {
        if (error) *error = teb::makeError(TEBErrorCodeGeneric, str(ex.what()));
        return nil;
    }
    return self;
}

- (void)dealloc {
    [self stopWithTimeout:2];
}

- (void)startEventDeliveryWithHandler:(TEBEventHandler)handler {
    auto core = _core;
    if (core->stopped.load() || core->pump.joinable()) return;
    {
        std::lock_guard<std::mutex> lock(core->handlerMutex);
        core->handler = [handler copy];
    }
    core->pump = std::thread([core] { core->pumpLoop(); });
}

- (NSArray<NSString *> *)applySettings:(NSDictionary<NSString *, id> *)settings {
    NSMutableArray<NSString *> *unknown = [NSMutableArray array];
    if (_core->stopped.load()) return unknown;
    lt::settings_pack pack = packFromDictionary(settings, unknown);
    _core->session->apply_settings(std::move(pack));
    return unknown;
}

- (BOOL)isStopped { return _core->stopped.load(); }

- (void)stopWithTimeout:(NSTimeInterval)timeout {
    auto core = _core;
    if (!core || core->stopped.exchange(true)) return;
    core->stopping.store(true);
    {
        std::lock_guard<std::mutex> lock(core->handlerMutex);
        core->handler = nil;
    }
    if (core->pump.joinable()) {
        if (core->pump.get_id() == std::this_thread::get_id()) core->pump.detach();
        else core->pump.join();
    }
    if (core->session) {
        lt::settings_pack pack;
        pack.set_int(lt::settings_pack::stop_tracker_timeout, std::max(1, static_cast<int>(timeout)));
        core->session->apply_settings(std::move(pack));
        lt::session_proxy proxy = core->session->abort();
        core->session.reset();
        // The proxy's destructor blocks until libtorrent has finished shutting down
        // (bounded by stop_tracker_timeout).
    }
    std::lock_guard<std::mutex> lock(core->tableMutex);
    core->handles.clear();
    core->hashToID.clear();
}

#define TEB_REQUIRE_SESSION(ret) if (_core->stopped.load() || !_core->session) { return ret; }
#define TEB_HANDLE_OR(ret) TEB_REQUIRE_SESSION(ret) lt::torrent_handle h = _core->handle(torrentID); if (!h.is_valid()) { return ret; }

// MARK: - Adding and removing

- (NSString *)addTorrent:(TEBAddTorrentParams *)p error:(NSError **)error {
    if (_core->stopped.load() || !_core->session) {
        if (error) *error = teb::makeError(TEBErrorCodeSessionStopped, @"The torrent engine has stopped.");
        return nil;
    }
    lt::add_torrent_params atp;
    lt::error_code ec;
    try {
        if (p.resumeData.length > 0) {
            atp = lt::read_resume_data({static_cast<char const *>(p.resumeData.bytes), static_cast<std::ptrdiff_t>(p.resumeData.length)}, ec);
            if (ec) {
                if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, ec);
                return nil;
            }
        } else if (p.torrentData.length > 0) {
            lt::load_torrent_limits limits;
            limits.max_buffer_size = 64 * 1024 * 1024;
            atp = lt::load_torrent_buffer({static_cast<char const *>(p.torrentData.bytes), static_cast<std::ptrdiff_t>(p.torrentData.length)}, ec, limits);
            if (ec) {
                if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, ec);
                return nil;
            }
        } else if (p.magnetURI.length > 0) {
            lt::parse_magnet_uri(cxx(p.magnetURI), atp, ec);
            if (ec) {
                if (error) *error = teb::makeError(TEBErrorCodeInvalidMagnet, ec);
                return nil;
            }
        } else {
            if (error) *error = teb::makeError(TEBErrorCodeInvalidArgument, @"Nothing to add.");
            return nil;
        }
    } catch (std::exception const &ex) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, str(ex.what()));
        return nil;
    }

    lt::info_hash_t const ih = atp.ti ? atp.ti->info_hashes() : atp.info_hashes;
    std::string const torrentID = teb::idFor(ih);
    if (torrentID.empty()) {
        if (error) *error = teb::makeError(TEBErrorCodeInvalidTorrent, @"The torrent has no info hash.");
        return nil;
    }

    // Resume data carries its own save path and state; everything else is set here.
    if (p.resumeData.length == 0) {
        atp.save_path = cxx(p.savePath);
        atp.flags &= ~(lt::torrent_flags::paused | lt::torrent_flags::auto_managed | lt::torrent_flags::sequential_download
                       | lt::torrent_flags::seed_mode);
        if (p.paused) atp.flags |= lt::torrent_flags::paused;
        if (p.autoManaged) atp.flags |= lt::torrent_flags::auto_managed;
        if (p.sequential) atp.flags |= lt::torrent_flags::sequential_download;
        if (p.seedMode) atp.flags |= lt::torrent_flags::seed_mode;
        if (p.disableDHT) atp.flags |= lt::torrent_flags::disable_dht;
        if (p.disablePEX) atp.flags |= lt::torrent_flags::disable_pex;
        if (p.disableLSD) atp.flags |= lt::torrent_flags::disable_lsd;
        atp.storage_mode = p.preallocate ? lt::storage_mode_allocate : lt::storage_mode_sparse;
        atp.download_limit = p.downloadLimit > 0 ? p.downloadLimit : -1;
        atp.upload_limit = p.uploadLimit > 0 ? p.uploadLimit : -1;
        atp.max_connections = p.maxConnections;
        atp.max_uploads = p.maxUploads;
        if (p.filePriorities) {
            atp.file_priorities.clear();
            for (NSNumber *n in p.filePriorities) atp.file_priorities.push_back(lt::download_priority_t(static_cast<std::uint8_t>(std::clamp(n.intValue, 0, 7))));
        }
        int tier = atp.tracker_tiers.empty() ? 0 : (*std::max_element(atp.tracker_tiers.begin(), atp.tracker_tiers.end()) + 1);
        for (NSString *url in p.extraTrackers) {
            std::string u = cxx(url);
            if (std::find(atp.trackers.begin(), atp.trackers.end(), u) != atp.trackers.end()) continue;
            if (atp.tracker_tiers.size() < atp.trackers.size()) atp.tracker_tiers.resize(atp.trackers.size(), 0);
            atp.trackers.push_back(u);
            atp.tracker_tiers.push_back(tier++);
        }
    }
    atp.flags |= lt::torrent_flags::duplicate_is_error;

    {
        std::lock_guard<std::mutex> lock(_core->tableMutex);
        if (_core->handles.count(torrentID) ||
            (ih.has_v1() && _core->hashToID.count(teb::hex(ih.v1))) ||
            (ih.has_v2() && _core->hashToID.count(teb::hex(ih.v2)))) {
            std::string existing = _core->resolveLocked(ih);
            if (error) *error = teb::makeError(TEBErrorCodeDuplicateTorrent, @"This torrent is already in Torrentia.",
                                               @{ @"torrentID": str(existing) });
            return nil;
        }
    }

    lt::torrent_handle h = _core->session->add_torrent(std::move(atp), ec);
    if (ec || !h.is_valid()) {
        if (ec == lt::errors::duplicate_torrent) {
            if (error) *error = teb::makeError(TEBErrorCodeDuplicateTorrent, @"This torrent is already in Torrentia.",
                                               @{ @"torrentID": str(torrentID) });
        } else if (error) {
            *error = teb::makeError(TEBErrorCodeInvalidTorrent, ec);
        }
        return nil;
    }
    _core->registerTorrent(torrentID, h, h.info_hashes());
    return str(torrentID);
}

- (BOOL)removeTorrent:(NSString *)torrentID deleteFiles:(BOOL)deleteFiles error:(NSError **)error {
    if (_core->stopped.load() || !_core->session) {
        if (error) *error = teb::makeError(TEBErrorCodeSessionStopped, @"The torrent engine has stopped.");
        return NO;
    }
    lt::torrent_handle h;
    {
        std::lock_guard<std::mutex> lock(_core->tableMutex);
        auto it = _core->handles.find(cxx(torrentID));
        if (it == _core->handles.end()) {
            if (error) *error = teb::makeError(TEBErrorCodeTorrentNotFound, @"The torrent was already removed.");
            return NO;
        }
        h = it->second;
        // Forget the handle now so later calls report "not found"; hash→ID mapping stays
        // until the removal alert so in-flight events still resolve.
        _core->handles.erase(it);
    }
    lt::remove_flags_t flags{};
    if (deleteFiles) flags |= lt::session_handle::delete_files;
    _core->session->remove_torrent(h, flags);
    return YES;
}

- (BOOL)containsTorrent:(NSString *)torrentID {
    std::lock_guard<std::mutex> lock(_core->tableMutex);
    return _core->handles.count(cxx(torrentID)) > 0;
}

- (NSArray<NSString *> *)torrentIDs {
    std::lock_guard<std::mutex> lock(_core->tableMutex);
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:_core->handles.size()];
    for (auto const &kv : _core->handles) [ids addObject:str(kv.first)];
    return ids;
}

// MARK: - Status

- (NSArray<TEBTorrentStatus *> *)allStatuses {
    TEB_REQUIRE_SESSION(@[])
    std::vector<lt::torrent_status> statuses = _core->session->get_torrent_status([](lt::torrent_status const &) { return true; }, kListStatusFlags);
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:statuses.size()];
    @autoreleasepool {
        for (auto const &st : statuses) {
            std::string id = _core->resolve(st.info_hashes);
            if (![self containsTorrent:str(id)]) continue;   // being removed
            [result addObject:teb::makeStatus(st, id)];
        }
    }
    return result;
}

- (TEBTorrentStatus *)statusForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    try {
        lt::torrent_status st = h.status(kListStatusFlags | lt::torrent_handle::query_distributed_copies);
        return teb::makeStatus(st, cxx(torrentID));
    } catch (...) { return nil; }
}

- (void)postTorrentUpdates {
    TEB_REQUIRE_SESSION()
    _core->session->post_torrent_updates(kListStatusFlags);
}

- (void)postSessionStats {
    TEB_REQUIRE_SESSION()
    _core->session->post_session_stats();
}

// MARK: - Commands

- (void)pauseTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.unset_flags(lt::torrent_flags::auto_managed);
    h.pause(lt::torrent_handle::graceful_pause);
}

- (void)resumeTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.set_flags(lt::torrent_flags::auto_managed);
    h.resume();
}

- (void)forceStartTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.unset_flags(lt::torrent_flags::auto_managed);
    h.resume();
}

- (void)setAutoManaged:(BOOL)autoManaged torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    if (autoManaged) h.set_flags(lt::torrent_flags::auto_managed); else h.unset_flags(lt::torrent_flags::auto_managed);
}

- (void)forceRecheck:(NSString *)torrentID { TEB_HANDLE_OR() h.force_recheck(); }

- (void)forceReannounce:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.force_reannounce(0, -1, lt::torrent_handle::ignore_min_interval);
    h.force_dht_announce();
}

- (void)scrapeTracker:(NSString *)torrentID { TEB_HANDLE_OR() h.scrape_tracker(); }

- (void)setSequential:(BOOL)sequential torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    if (sequential) h.set_flags(lt::torrent_flags::sequential_download); else h.unset_flags(lt::torrent_flags::sequential_download);
}

- (void)setDownloadLimit:(int)down uploadLimit:(int)up torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.set_download_limit(down > 0 ? down : -1);
    h.set_upload_limit(up > 0 ? up : -1);
}

- (void)setMaxConnections:(int)connections maxUploads:(int)uploads torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.set_max_connections(connections > 0 ? connections : -1);
    h.set_max_uploads(uploads > 0 ? uploads : -1);
}

- (void)moveStorage:(NSString *)torrentID toPath:(NSString *)path {
    TEB_HANDLE_OR()
    h.move_storage(cxx(path), lt::move_flags_t::dont_replace);
}

- (void)locateStorage:(NSString *)torrentID atPath:(NSString *)path {
    TEB_HANDLE_OR()
    h.move_storage(cxx(path), lt::move_flags_t::reset_save_path);
}

- (NSData *)torrentFileForTorrent:(NSString *)torrentID resumeData:(NSData *)resumeData {
    TEB_HANDLE_OR(nil)
    lt::add_torrent_params atp;
    if (resumeData.length > 0) {
        lt::error_code ec;
        auto const *bytes = static_cast<char const *>(resumeData.bytes);
        atp = lt::read_resume_data(lt::span<char const>(bytes, static_cast<std::ptrdiff_t>(resumeData.length)), ec);
        if (ec) atp = lt::add_torrent_params();
    }
    if (!atp.ti || !atp.ti->is_valid()) {
        auto current = h.torrent_file();
        if (!current || !current->is_valid()) return nil;
        atp.ti = std::make_shared<lt::torrent_info>(*current);
    }
    atp.trackers.clear(); atp.tracker_tiers.clear(); atp.url_seeds.clear();
    for (auto const &t : h.trackers()) { atp.trackers.push_back(t.url); atp.tracker_tiers.push_back(t.tier); }
    for (auto const &s : h.url_seeds()) atp.url_seeds.push_back(s);
    // A v2 or hybrid torrent added from a magnet may not have every piece layer yet; then
    // write what we have rather than nothing.
    for (auto flags : {lt::write_torrent_flags_t{}, lt::write_flags::allow_missing_piece_layer}) {
        try {
            std::vector<char> buf = lt::write_torrent_file_buf(atp, flags);
            return [NSData dataWithBytes:buf.data() length:buf.size()];
        } catch (...) {}
    }
    return nil;
}

- (void)clearError:(NSString *)torrentID { TEB_HANDLE_OR() h.clear_error(); }

- (void)setPeerExchangeEnabled:(BOOL)enabled torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    if (enabled) h.unset_flags(lt::torrent_flags::disable_pex); else h.set_flags(lt::torrent_flags::disable_pex);
}

- (void)queuePositionUp:(NSString *)torrentID { TEB_HANDLE_OR() h.queue_position_up(); }
- (void)queuePositionDown:(NSString *)torrentID { TEB_HANDLE_OR() h.queue_position_down(); }
- (void)queuePositionTop:(NSString *)torrentID { TEB_HANDLE_OR() h.queue_position_top(); }
- (void)queuePositionBottom:(NSString *)torrentID { TEB_HANDLE_OR() h.queue_position_bottom(); }
- (void)setQueuePosition:(int)position torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    h.queue_position_set(lt::queue_position_t(std::max(0, position)));
}

// MARK: - Files

- (TEBTorrentMetadata *)metadataForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    std::shared_ptr<lt::torrent_info const> ti = h.torrent_file();
    if (!ti) return nil;
    lt::renamed_files renamed = h.get_renamed_files();
    std::vector<std::string> raw;
    try {
        lt::error_code ec;
        auto section = ti->info_section();
        lt::bdecode_node info = lt::bdecode(section, ec);
        if (!ec) raw = teb::rawPathsFromInfo(info);
    } catch (...) {}
    TEBTorrentMetadata *m = teb::makeMetadata(*ti, raw, &renamed, nil);
    NSMutableArray<TEBTrackerEntry *> *trackers = [NSMutableArray array];
    for (auto const &ae : h.trackers()) [trackers addObject:[[TEBTrackerEntry alloc] initWithURL:str(ae.url) tier:ae.tier]];
    m.trackers = trackers;
    NSMutableArray<NSString *> *seeds = [NSMutableArray array];
    for (auto const &u : h.url_seeds()) [seeds addObject:str(u)];
    m.webSeeds = seeds;
    return m;
}

- (NSArray<TEBFileStatus *> *)fileStatusesForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    std::shared_ptr<lt::torrent_info const> ti = h.torrent_file();
    if (!ti) return nil;
    lt::file_storage const &fs = ti->layout();
    lt::renamed_files renamed = h.get_renamed_files();
    std::vector<std::int64_t> progress;
    h.file_progress(progress, lt::torrent_handle::piece_granularity);
    std::vector<lt::download_priority_t> priorities = h.get_file_priorities();
    std::vector<int> availability;
    h.piece_availability(availability);

    NSMutableArray<TEBFileStatus *> *result = [NSMutableArray arrayWithCapacity:static_cast<NSUInteger>(fs.num_files())];
    @autoreleasepool {
        for (auto const i : fs.file_range()) {
            int const idx = static_cast<int>(i);
            TEBFileStatus *f = [[TEBFileStatus alloc] initInternal];
            f.index = idx;
            f.path = str(renamed.file_path(fs, i));
            f.size = fs.file_size(i);
            f.downloaded = idx < static_cast<int>(progress.size()) ? std::min(progress[static_cast<std::size_t>(idx)], f.size) : 0;
            f.priority = idx < static_cast<int>(priorities.size()) ? static_cast<int>(static_cast<std::uint8_t>(priorities[static_cast<std::size_t>(idx)])) : 4;
            f.flags = teb::fileFlags(fs.file_flags(i));
            if (f.size > 0) {
                f.firstPiece = static_cast<int>(fs.map_file(i, 0, 1).piece);
                f.lastPiece = static_cast<int>(fs.map_file(i, f.size - 1, 1).piece);
            }
            if (!availability.empty() && f.size > 0 && f.lastPiece < static_cast<int>(availability.size())) {
                double sum = 0;
                for (int pc = f.firstPiece; pc <= f.lastPiece; ++pc) sum += availability[static_cast<std::size_t>(pc)];
                f.availability = sum / (f.lastPiece - f.firstPiece + 1);
            } else {
                f.availability = -1;
            }
            [result addObject:f];
        }
    }
    return result;
}

- (NSString *)pathOfFile:(NSInteger)fileIndex torrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    std::shared_ptr<lt::torrent_info const> ti = h.torrent_file();
    if (!ti || fileIndex < 0 || fileIndex >= ti->num_files()) return nil;
    return str(h.get_renamed_files().file_path(ti->layout(), lt::file_index_t(static_cast<int>(fileIndex))));
}

- (void)setFilePriorities:(NSArray<NSNumber *> *)priorities torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    std::vector<lt::download_priority_t> v;
    v.reserve(priorities.count);
    for (NSNumber *n in priorities) v.push_back(lt::download_priority_t(static_cast<std::uint8_t>(std::clamp(n.intValue, 0, 7))));
    h.prioritize_files(v);
}

- (void)setPriority:(int)priority forFileIndexes:(NSIndexSet *)indexes torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    std::vector<lt::download_priority_t> v = h.get_file_priorities();
    auto const prio = lt::download_priority_t(static_cast<std::uint8_t>(std::clamp(priority, 0, 7)));
    for (NSUInteger idx = indexes.firstIndex; idx != NSNotFound; idx = [indexes indexGreaterThanIndex:idx]) {
        if (idx < v.size()) v[idx] = prio;
    }
    h.prioritize_files(v);
}

- (void)renameFile:(NSInteger)fileIndex to:(NSString *)newRelativePath torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    std::shared_ptr<lt::torrent_info const> ti = h.torrent_file();
    if (!ti || fileIndex < 0 || fileIndex >= ti->num_files()) return;   // libtorrent doesn't check
    h.rename_file(lt::file_index_t(static_cast<int>(fileIndex)), cxx(newRelativePath));
}

// MARK: - Pieces

- (NSData *)pieceStatesForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    lt::torrent_status st = h.status(lt::torrent_handle::query_pieces);
    if (!st.has_metadata) return nil;
    int const n = st.pieces.size();
    NSMutableData *data = [NSMutableData dataWithLength:static_cast<NSUInteger>(n)];
    auto *bytes = static_cast<uint8_t *>(data.mutableBytes);
    for (int i = 0; i < n; ++i) bytes[i] = st.pieces.get_bit(lt::piece_index_t(i)) ? 2 : 0;
    std::vector<lt::partial_piece_info> queue;
    h.get_download_queue(queue);
    for (auto const &pp : queue) {
        int const idx = static_cast<int>(pp.piece_index);
        if (idx >= 0 && idx < n && bytes[idx] == 0) bytes[idx] = 1;
    }
    return data;
}

- (NSData *)pieceAvailabilityForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    std::vector<int> availability;
    h.piece_availability(availability);
    NSMutableData *data = [NSMutableData dataWithLength:availability.size()];
    auto *bytes = static_cast<uint8_t *>(data.mutableBytes);
    for (std::size_t i = 0; i < availability.size(); ++i) bytes[i] = static_cast<uint8_t>(std::clamp(availability[i], 0, 255));
    return data;
}

- (BOOL)havePiecesFrom:(int)firstPiece through:(int)lastPiece torrent:(NSString *)torrentID {
    TEB_HANDLE_OR(NO)
    lt::torrent_status st = h.status(lt::torrent_handle::query_pieces);
    if (!st.has_metadata || firstPiece < 0 || lastPiece >= st.pieces.size() || firstPiece > lastPiece) return NO;
    for (int i = firstPiece; i <= lastPiece; ++i) {
        if (!st.pieces.get_bit(lt::piece_index_t(i))) return NO;
    }
    return YES;
}

- (BOOL)pieceRangeForFile:(NSInteger)fileIndex offset:(int64_t)offset length:(int64_t)length
                  torrent:(NSString *)torrentID first:(int *)first last:(int *)last {
    TEB_HANDLE_OR(NO)
    std::shared_ptr<lt::torrent_info const> ti = h.torrent_file();
    if (!ti || fileIndex < 0 || fileIndex >= ti->num_files()) return NO;
    lt::file_storage const &fs = ti->layout();
    lt::file_index_t const fi(static_cast<int>(fileIndex));
    int64_t const size = fs.file_size(fi);
    if (size <= 0 || offset < 0 || offset >= size) return NO;
    int64_t const end = std::min(size, offset + std::max<int64_t>(1, length)) - 1;
    if (first) *first = static_cast<int>(fs.map_file(fi, offset, 1).piece);
    if (last) *last = static_cast<int>(fs.map_file(fi, end, 1).piece);
    return YES;
}

- (void)setPieceDeadlines:(NSArray<NSNumber *> *)pieces startingMilliseconds:(int)ms step:(int)step torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    int deadline = ms;
    for (NSNumber *n in pieces) {
        h.set_piece_deadline(lt::piece_index_t(n.intValue), deadline);
        deadline += step;
    }
}

- (void)clearPieceDeadlines:(NSString *)torrentID { TEB_HANDLE_OR() h.clear_piece_deadlines(); }

- (void)setPiecePriority:(int)priority pieces:(NSArray<NSNumber *> *)pieces torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    std::vector<std::pair<lt::piece_index_t, lt::download_priority_t>> v;
    auto const prio = lt::download_priority_t(static_cast<std::uint8_t>(std::clamp(priority, 0, 7)));
    for (NSNumber *n in pieces) v.emplace_back(lt::piece_index_t(n.intValue), prio);
    h.prioritize_pieces(v);
}

// MARK: - Peers and trackers

- (NSArray<TEBPeer *> *)peersForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    std::vector<lt::peer_info> peers;
    h.get_peer_info(peers);
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:peers.size()];
    @autoreleasepool {
        for (auto const &p : peers) [result addObject:teb::makePeer(p)];
    }
    return result;
}

- (void)connectPeer:(NSString *)address port:(int)port torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    boost::system::error_code ec;
    auto addr = boost::asio::ip::make_address(cxx(address), ec);
    if (ec || port <= 0 || port > 65535) return;
    h.connect_peer(lt::tcp::endpoint(addr, static_cast<unsigned short>(port)));
}

- (NSArray<TEBTracker *> *)trackersForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    std::vector<lt::announce_entry> trackers = h.trackers();
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:trackers.size()];
    for (auto const &ae : trackers) [result addObject:teb::makeTracker(ae)];
    return result;
}

- (void)replaceTrackers:(NSArray<TEBTrackerEntry *> *)trackers torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    std::vector<lt::announce_entry> v;
    for (TEBTrackerEntry *t in trackers) {
        lt::announce_entry ae(cxx(t.url));
        ae.tier = static_cast<std::uint8_t>(std::clamp(t.tier, 0, 255));
        v.push_back(ae);
    }
    h.replace_trackers(v);
}

- (void)addTracker:(TEBTrackerEntry *)tracker torrent:(NSString *)torrentID {
    TEB_HANDLE_OR()
    lt::announce_entry ae(cxx(tracker.url));
    ae.tier = static_cast<std::uint8_t>(std::clamp(tracker.tier, 0, 255));
    h.add_tracker(ae);
}

- (NSArray<NSString *> *)webSeedsForTorrent:(NSString *)torrentID {
    TEB_HANDLE_OR(nil)
    NSMutableArray *result = [NSMutableArray array];
    for (auto const &s : h.url_seeds()) [result addObject:str(s)];
    return result;
}

- (void)addWebSeed:(NSString *)url torrent:(NSString *)torrentID { TEB_HANDLE_OR() h.add_url_seed(cxx(url)); }
- (void)removeWebSeed:(NSString *)url torrent:(NSString *)torrentID { TEB_HANDLE_OR() h.remove_url_seed(cxx(url)); }

// MARK: - Resume data

- (BOOL)requestResumeData:(NSString *)torrentID onlyIfModified:(BOOL)onlyIfModified {
    TEB_HANDLE_OR(NO)
    lt::resume_data_flags_t flags = lt::torrent_handle::save_info_dict;
    if (onlyIfModified) flags |= lt::torrent_handle::only_if_modified;
    h.save_resume_data(flags);
    return YES;
}

- (NSInteger)requestResumeDataForAllOnlyIfModified:(BOOL)onlyIfModified {
    TEB_REQUIRE_SESSION(0)
    std::vector<lt::torrent_handle> handles;
    {
        std::lock_guard<std::mutex> lock(_core->tableMutex);
        for (auto const &kv : _core->handles) handles.push_back(kv.second);
    }
    lt::resume_data_flags_t flags = lt::torrent_handle::save_info_dict;
    if (onlyIfModified) flags |= lt::torrent_handle::only_if_modified;
    NSInteger count = 0;
    for (auto &h : handles) {
        if (!h.is_valid()) continue;
        h.save_resume_data(flags);
        ++count;
    }
    return count;
}

// MARK: - Session

- (NSData *)sessionStateData {
    TEB_REQUIRE_SESSION(nil)
    std::vector<char> buf = lt::write_session_params_buf(_core->session->session_state(lt::session_handle::save_dht_state),
                                                         lt::session_handle::save_dht_state);
    return [NSData dataWithBytes:buf.data() length:buf.size()];
}

- (void)pauseSession { TEB_REQUIRE_SESSION() _core->session->pause(); }
- (void)resumeSession { TEB_REQUIRE_SESSION() _core->session->resume(); }
- (BOOL)isSessionPaused { TEB_REQUIRE_SESSION(NO) return _core->session->is_paused(); }
- (int)listenPort { TEB_REQUIRE_SESSION(0) return _core->session->listen_port(); }
- (BOOL)isListening { TEB_REQUIRE_SESSION(NO) return _core->session->is_listening(); }

- (void)setIPFilterIPv4:(NSData *)v4 IPv6:(NSData *)v6 {
    TEB_REQUIRE_SESSION()
    lt::ip_filter filter;
    auto const *b4 = static_cast<uint8_t const *>(v4.bytes);
    for (NSUInteger off = 0; off + 8 <= v4.length; off += 8) {
        boost::asio::ip::address_v4::bytes_type s, e;
        std::memcpy(s.data(), b4 + off, 4);
        std::memcpy(e.data(), b4 + off + 4, 4);
        filter.add_rule(boost::asio::ip::address_v4(s), boost::asio::ip::address_v4(e), lt::ip_filter::blocked);
    }
    auto const *b6 = static_cast<uint8_t const *>(v6.bytes);
    for (NSUInteger off = 0; off + 32 <= v6.length; off += 32) {
        boost::asio::ip::address_v6::bytes_type s, e;
        std::memcpy(s.data(), b6 + off, 16);
        std::memcpy(e.data(), b6 + off + 16, 16);
        filter.add_rule(boost::asio::ip::address_v6(s), boost::asio::ip::address_v6(e), lt::ip_filter::blocked);
    }
    _core->session->set_ip_filter(std::move(filter));
}

- (void)setRateLimitsApplyToLocalPeers:(BOOL)apply {
    TEB_REQUIRE_SESSION()
    using boost::asio::ip::make_address_v4;
    using boost::asio::ip::make_address_v6;
    std::uint32_t const global = 1u << static_cast<std::uint32_t>(lt::session_handle::global_peer_class_id);
    std::uint32_t const local = 1u << static_cast<std::uint32_t>(lt::session_handle::local_peer_class_id);
    lt::ip_filter f;
    f.add_rule(make_address_v4("0.0.0.0"), make_address_v4("255.255.255.255"), global);
    f.add_rule(make_address_v6("::"), make_address_v6("ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"), global);
    if (!apply) {
        // Mirror libtorrent's default: private ranges, link-local and loopback are "local".
        std::pair<char const *, char const *> const v4[] = {
            {"10.0.0.0", "10.255.255.255"}, {"172.16.0.0", "172.31.255.255"}, {"192.168.0.0", "192.168.255.255"},
            {"169.254.0.0", "169.254.255.255"}, {"127.0.0.0", "127.255.255.255"}};
        for (auto const &r : v4) f.add_rule(make_address_v4(r.first), make_address_v4(r.second), local);
        std::pair<char const *, char const *> const v6[] = {
            {"fc00::", "fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"}, {"fe80::", "febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff"}, {"::1", "::1"}};
        for (auto const &r : v6) f.add_rule(make_address_v6(r.first), make_address_v6(r.second), local);
    }
    _core->session->set_peer_class_filter(f);
}

+ (NSArray<NSString *> *)reportedCounterNames {
    NSMutableArray *names = [NSMutableArray array];
    for (auto const &n : reportedCounterNamesVector()) [names addObject:str(n)];
    return names;
}

@end
