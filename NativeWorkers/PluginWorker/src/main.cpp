#include <juce_audio_processors/juce_audio_processors.h>
#include <juce_gui_basics/juce_gui_basics.h>
#include <juce_core/juce_core.h>

#include <CoreFoundation/CoreFoundation.h>
#include <cmath>
#include <cstdint>
#include <csignal>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <memory>
#include <poll.h>
#include <string>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>
#include <utility>

namespace {

constexpr uint32_t kMaxFrameBytes = 1048576; // 1 MiB
constexpr int kMaxShmFrames = 4096;
constexpr size_t kMaxShmBytes = 98304; // Contract limit

bool readExact(void* dst, size_t n) {
    auto* ptr = static_cast<uint8_t*>(dst);
    size_t got = 0;
    while (got < n) {
        ssize_t r = ::read(STDIN_FILENO, ptr + got, n - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (r == 0) return false;
        got += static_cast<size_t>(r);
    }
    return true;
}

bool writeExact(const void* src, size_t n) {
    const auto* ptr = static_cast<const uint8_t*>(src);
    size_t sent = 0;
    while (sent < n) {
        ssize_t w = ::write(STDOUT_FILENO, ptr + sent, n - sent);
        if (w < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (w == 0) return false;
        sent += static_cast<size_t>(w);
    }
    return true;
}

bool readFrame(juce::var& outVar) {
    uint8_t hdr[4]{};
    if (!readExact(hdr, 4)) return false;
    uint32_t len = static_cast<uint32_t>(hdr[0]) |
                   (static_cast<uint32_t>(hdr[1]) << 8) |
                   (static_cast<uint32_t>(hdr[2]) << 16) |
                   (static_cast<uint32_t>(hdr[3]) << 24);
    if (len == 0 || len > kMaxFrameBytes) return false;
    std::string buf(len, '\0');
    if (!readExact(buf.data(), len)) return false;
    auto parsed = juce::JSON::parse(juce::String::fromUTF8(buf.data(), static_cast<int>(len)));
    if (!parsed.isObject()) return false;
    outVar = parsed;
    return true;
}

juce::var makeError(const juce::String& code, const juce::String& msg);

bool writeFrame(const juce::var& v) {
    auto jsonStr = juce::JSON::toString(v, true);
    if (jsonStr.getNumBytesAsUTF8() > kMaxFrameBytes) {
        auto error = makeError("FRAME_TOO_LARGE", "Control response exceeds 1 MiB");
        error.getDynamicObject()->setProperty("seq", v["seq"]);
        error.getDynamicObject()->setProperty("launchToken", v["launchToken"]);
        jsonStr = juce::JSON::toString(error, true);
    }
    auto utf8 = jsonStr.toRawUTF8();
    uint32_t len = static_cast<uint32_t>(std::strlen(utf8));
    uint8_t hdr[4]{
        static_cast<uint8_t>(len & 0xff),
        static_cast<uint8_t>((len >> 8) & 0xff),
        static_cast<uint8_t>((len >> 16) & 0xff),
        static_cast<uint8_t>((len >> 24) & 0xff),
    };
    return writeExact(hdr, 4) && writeExact(utf8, len);
}

juce::var makeError(const juce::String& code, const juce::String& msg) {
    auto* obj = new juce::DynamicObject();
    obj->setProperty("ok", false);
    obj->setProperty("error", code);
    obj->setProperty("message", msg);
    return juce::var(obj);
}

juce::var makeOk() {
    auto* obj = new juce::DynamicObject();
    obj->setProperty("ok", true);
    return juce::var(obj);
}

class EditorWindow final : public juce::DocumentWindow {
public:
    EditorWindow(const juce::String& title, juce::AudioProcessorEditor* editor)
        : DocumentWindow(title, juce::Colours::darkgrey, DocumentWindow::closeButton) {
        setUsingNativeTitleBar(true);
        setContentOwned(editor, true);
        setResizable(editor->isResizable(), false);
        centreWithSize(editor->getWidth(), editor->getHeight());
        setVisible(true);
    }
    void closeButtonPressed() override { setVisible(false); }
};

struct WorkerState {
    juce::AudioPluginFormatManager formatManager;
    std::unique_ptr<juce::AudioPluginInstance> instance;
    std::unique_ptr<EditorWindow> editorWindow;
    double sampleRate = 48000.0;
    int maxBlockSize = 512;
    int numChannels = 2;
    int keyChannels = 0;
    bool prepared = false;

    WorkerState() {
        juce::addDefaultFormatsToManager(formatManager);
    }

    ~WorkerState() {
        editorWindow.reset();
        if (instance) {
            if (prepared) instance->releaseResources();
            instance.reset();
        }
    }
};

static int selectDescription(const juce::OwnedArray<juce::PluginDescription>& descs,
                             const juce::String& path, const juce::String& requestedName,
                             const juce::String& requestedNativeId) {
        int chosenIndex = -1;
        const auto bundle = juce::File(path);
        const auto canonicalPath = bundle.getFullPathName();
        const auto displayName = bundle.getFileNameWithoutExtension();
        const bool legacyBundleId = requestedNativeId.isNotEmpty() && requestedNativeId == canonicalPath;
        for (int i = 0; i < descs.size(); ++i) {
            const bool singleton = descs.size() == 1;
            const bool nameMatches = requestedName.isEmpty() || descs[i]->name == requestedName ||
                (singleton && requestedName == displayName);
            const bool idMatches = requestedNativeId.isEmpty() ||
                descs[i]->createIdentifierString() == requestedNativeId || (singleton && legacyBundleId);
            // A shell requires a class identifier or an exact, unique class name.
            if (!singleton && (legacyBundleId || (requestedNativeId.isEmpty() && requestedName.isEmpty()))) continue;
            if (nameMatches && idMatches) {
                if (chosenIndex >= 0) return -2;
                chosenIndex = i;
            }
        }
        return chosenIndex;
}

juce::var handleOp(WorkerState& st, const juce::var& req) {
    const auto* expectedTok = std::getenv("AUDIOSTUDIO_LAUNCH_TOKEN");
    if (expectedTok != nullptr && std::strlen(expectedTok) > 0) {
        if (req["launchToken"].toString() != juce::String(expectedTok)) {
            return makeError("LAUNCH_TOKEN_MISMATCH", "Invalid launch token");
        }
    }

    const auto op = req["op"].toString();
    if (op == "hello") {
        auto res = makeOk();
        res.getDynamicObject()->setProperty("version", "6.1");
        res.getDynamicObject()->setProperty("juceRevision", juce::String(JUCE_MAJOR_VERSION) + "." + juce::String(JUCE_MINOR_VERSION) + "." + juce::String(JUCE_BUILDNUMBER));
        res.getDynamicObject()->setProperty("maxShmFrames", kMaxShmFrames);
        res.getDynamicObject()->setProperty("maxShmBytes", static_cast<int>(kMaxShmBytes));
        return res;
    }

    if (op == "load") {
        const auto path = req["path"].toString();
        const auto formatHint = req["format"].toString();
        if (path.isEmpty()) return makeError("INVALID_ARGUMENT", "Missing plugin path");

        st.editorWindow.reset();
        if (st.instance) {
            if (st.prepared) st.instance->releaseResources();
            st.instance.reset();
            st.prepared = false;
        }

        juce::OwnedArray<juce::PluginDescription> descs;
        for (int i = 0; i < st.formatManager.getNumFormats(); ++i) {
            auto* fmt = st.formatManager.getFormat(i);
            if (formatHint.isNotEmpty()) {
                const auto fname = fmt->getName();
                if (formatHint == "VST3" && !fname.containsIgnoreCase("VST3")) continue;
                if ((formatHint == "AUv2" || formatHint == "AudioUnit") && !fname.containsIgnoreCase("AudioUnit")) continue;
            }
            if (fmt->fileMightContainThisPluginType(path)) {
                fmt->findAllTypesForFile(descs, path);
            }
        }
        if (descs.isEmpty()) {
            return makeError("PLUGIN_LOAD_FAILED", "No compatible plugin descriptions found at path");
        }
        const auto requestedName = req["pluginName"].toString();
        const auto requestedNativeId = req["nativeId"].toString();
        const int chosenIndex = selectDescription(descs, path, requestedName, requestedNativeId);
        if (chosenIndex == -2) return makeError("PLUGIN_LOAD_FAILED", "Plugin identity is ambiguous");
        if (chosenIndex < 0) return makeError("PLUGIN_LOAD_FAILED", "Requested plugin identity was not found; a shell requires an exact class identity");
        auto* chosenDesc = descs[chosenIndex];
        juce::String err;
        st.instance = st.formatManager.createPluginInstance(*chosenDesc, st.sampleRate, st.maxBlockSize, err);
        if (!st.instance) {
            return makeError("PLUGIN_INSTANTIATE_FAILED", err.isEmpty() ? "createPluginInstance returned null" : err);
        }
        auto res = makeOk();
        res.getDynamicObject()->setProperty("name", chosenDesc->name);
        res.getDynamicObject()->setProperty("nativeId", chosenDesc->createIdentifierString());
        res.getDynamicObject()->setProperty("manufacturer", chosenDesc->manufacturerName);
        res.getDynamicObject()->setProperty("version", chosenDesc->version);
        res.getDynamicObject()->setProperty("format", chosenDesc->pluginFormatName);
        res.getDynamicObject()->setProperty("numParameters", static_cast<int>(st.instance->getParameters().size()));
        res.getDynamicObject()->setProperty("latencySamples", st.instance->getLatencySamples());
        return res;
    }

    if (op == "prepare") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        const double sampleRate = req.hasProperty("sampleRate") ? static_cast<double>(req["sampleRate"]) : 48000.0;
        const int requestedBlock = req.hasProperty("blockSize") ? static_cast<int>(req["blockSize"]) : 1024;
        const int channels = req.hasProperty("channels") ? static_cast<int>(req["channels"]) : 2;
        const int keyChannels = req.hasProperty("keyChannels") ? static_cast<int>(req["keyChannels"]) : 0;
        if (!std::isfinite(sampleRate) || sampleRate <= 0 || requestedBlock < 1 || requestedBlock > kMaxShmFrames ||
            channels < 1 || channels > 2 || keyChannels < 0 || keyChannels > 2)
            return makeError("INVALID_PREPARE", "Invalid sample rate, block size or channel count");
        auto layout = st.instance->getBusesLayout();
        if (layout.inputBuses.isEmpty() || layout.outputBuses.isEmpty() || (keyChannels > 0 && layout.inputBuses.size() < 2))
            return makeError("UNSUPPORTED_BUS_LAYOUT", "Requested main/sidechain bus is unavailable");
        auto chSet = channels == 1 ? juce::AudioChannelSet::mono() : juce::AudioChannelSet::stereo();
        layout.inputBuses.set(0, chSet);
        layout.outputBuses.set(0, chSet);
        for (int bus = 1; bus < layout.inputBuses.size(); ++bus) layout.inputBuses.set(bus, juce::AudioChannelSet::disabled());
        for (int bus = 1; bus < layout.outputBuses.size(); ++bus) layout.outputBuses.set(bus, juce::AudioChannelSet::disabled());
        if (layout.inputBuses.size() > 1) {
            auto scSet = (keyChannels == 1) ? juce::AudioChannelSet::mono()
                       : (keyChannels == 2 ? juce::AudioChannelSet::stereo() : juce::AudioChannelSet::disabled());
            layout.inputBuses.set(1, scSet);
        }
        if (!st.instance->checkBusesLayoutSupported(layout))
            return makeError("UNSUPPORTED_BUS_LAYOUT", "Plugin does not support requested bus layout");
        if (st.prepared) { st.instance->releaseResources(); st.prepared = false; }
        if (!st.instance->setBusesLayout(layout)) return makeError("UNSUPPORTED_BUS_LAYOUT", "Plugin rejected bus layout");
        st.sampleRate = sampleRate;
        st.maxBlockSize = requestedBlock;
        st.numChannels = channels;
        st.keyChannels = keyChannels;
        st.instance->prepareToPlay(st.sampleRate, st.maxBlockSize);
        st.prepared = true;
        auto res = makeOk();
        res.getDynamicObject()->setProperty("latencySamples", st.instance->getLatencySamples());
        return res;
    }

    if (op == "readParams") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        juce::Array<juce::var> list;
        const auto& params = st.instance->getParameters();
        for (int i = 0; i < params.size(); ++i) {
            auto* p = params[i];
            juce::DynamicObject::Ptr po = new juce::DynamicObject();
            const double curVal = static_cast<double>(p->getValue());
            const double defVal = static_cast<double>(p->getDefaultValue());
            if (!std::isfinite(curVal) || !std::isfinite(defVal)) return makeError("INVALID_PARAMETER_METADATA", "Plugin parameter is non-finite");
            const bool meter = (static_cast<int>(p->getCategory()) >> 16) == 2;
            juce::String stableId = juce::String(i);
            if (auto* withId = dynamic_cast<juce::AudioProcessorParameterWithID*>(p)) {
                if (withId->paramID.isNotEmpty()) stableId = withId->paramID;
            }
            const auto paramName = p->getName(128);
            const bool hidden = !p->isAutomatable() && paramName.trim().isEmpty();
            po->setProperty("index", i);
            po->setProperty("nativeParamId", stableId);
            po->setProperty("name", paramName);
            po->setProperty("label", p->getLabel());
            po->setProperty("unit", p->getLabel());
            po->setProperty("value", curVal);
            po->setProperty("normalized", curVal);
            po->setProperty("defaultValue", defVal);
            po->setProperty("defaultNormalized", defVal);
            po->setProperty("text", p->getCurrentValueAsText());
            po->setProperty("stepCount", p->getNumSteps());
            po->setProperty("discrete", p->isDiscrete());
            po->setProperty("boolean", p->isBoolean());
            po->setProperty("automatable", p->isAutomatable());
            po->setProperty("meta", p->isMetaParameter());
            po->setProperty("readOnly", meter);
            po->setProperty("hidden", hidden);
            po->setProperty("meter", meter);
            list.add(juce::var(po.get()));
        }
        auto res = makeOk();
        res.getDynamicObject()->setProperty("parameters", juce::var(list));
        return res;
    }

    if (op == "setParams") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        const auto& params = st.instance->getParameters();
        const auto& items = req["params"];
        if (!items.isArray()) return makeError("INVALID_PARAMETER", "params must be an array");
        std::vector<std::pair<juce::AudioProcessorParameter*, float>> updates;
        if (items.isArray()) {
            for (int i = 0; i < items.size(); ++i) {
                const auto& item = items[i];
                int idx = -1;
                if (item.hasProperty("index")) {
                    const auto value = item["index"];
                    if (!(value.isInt() || value.isInt64())) return makeError("INVALID_PARAMETER", "index must be an integer");
                    const auto index = static_cast<juce::int64>(value);
                    if (index < 0 || index >= params.size()) return makeError("INVALID_PARAMETER", "Unknown plugin parameter");
                    idx = static_cast<int>(index);
                } else if (item.hasProperty("nativeParamId")) {
                    const auto nidStr = item["nativeParamId"].toString().trim();
                    for (int j = 0; j < params.size(); ++j) {
                        if (auto* withId = dynamic_cast<juce::AudioProcessorParameterWithID*>(params[j])) {
                            if (withId->paramID == nidStr) {
                                idx = j;
                                break;
                            }
                        }
                    }
                    if (idx < 0 && nidStr.isNotEmpty() && nidStr.containsOnly("0123456789")) {
                        idx = nidStr.getIntValue();
                    }
                    if (idx < 0) {
                        for (int j = 0; j < params.size(); ++j) {
                            if (params[j]->getName(128) == nidStr) {
                                idx = j;
                                break;
                            }
                        }
                    }
                }
                if (idx < 0 || idx >= params.size()) return makeError("INVALID_PARAMETER", "Unknown plugin parameter");
                if ((static_cast<int>(params[idx]->getCategory()) >> 16) == 2) return makeError("READ_ONLY_PARAMETER", "Meters cannot be edited");
                double rawVal = 0.0;
                if (item.hasProperty("normalized")) {
                    rawVal = static_cast<double>(item["normalized"]);
                } else if (item.hasProperty("value")) {
                    rawVal = static_cast<double>(item["value"]);
                } else {
                    return makeError("INVALID_PARAMETER", "Normalized value is required");
                }
                const auto value = item.hasProperty("normalized") ? item["normalized"] : item["value"];
                if (!(value.isInt() || value.isInt64() || value.isDouble()) || !std::isfinite(rawVal) || rawVal < 0 || rawVal > 1)
                    return makeError("INVALID_PARAMETER", "Normalized value must be finite and within 0..1");
                updates.emplace_back(params[idx], static_cast<float>(rawVal));
            }
        }
        for (auto [parameter, value] : updates) parameter->setValueNotifyingHost(value);
        auto res = makeOk();
        res.getDynamicObject()->setProperty("latencySamples", st.instance->getLatencySamples());
        return res;
    }

    if (op == "getState") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        juce::MemoryBlock mb;
        st.instance->getStateInformation(mb);
        auto res = makeOk();
        res.getDynamicObject()->setProperty("stateBase64", juce::Base64::toBase64(mb.getData(), mb.getSize()));
        res.getDynamicObject()->setProperty("bytes", static_cast<int>(mb.getSize()));
        return res;
    }

    if (op == "setState") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        if (!req.hasProperty("stateBase64") || !req["stateBase64"].isString())
            return makeError("INVALID_STATE", "stateBase64 must be a string");
        juce::MemoryBlock mb;
        juce::MemoryOutputStream decoded(mb, false);
        if (!juce::Base64::convertFromBase64(decoded, req["stateBase64"].toString())) {
            return makeError("INVALID_STATE", "Invalid base64 state");
        }
        decoded.flush();
        st.instance->setStateInformation(mb.getData(), static_cast<int>(mb.getSize()));
        auto res = makeOk();
        res.getDynamicObject()->setProperty("latencySamples", st.instance->getLatencySamples());
        return res;
    }

    if (op == "process") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        if (!st.prepared) return makeError("NOT_PREPARED", "Call prepare first");
        const int frames = static_cast<int>(req["frames"]);
        const int channels = req.hasProperty("channels") ? static_cast<int>(req["channels"]) : st.numChannels;
        const bool triRegion = req.hasProperty("layout") && req["layout"].toString() == "tri_region";
        const int keyChannels = (triRegion && req.hasProperty("keyChannels")) ? static_cast<int>(req["keyChannels"]) : 0;
        if (frames <= 0 || frames > kMaxShmFrames || channels <= 0 || channels > 2 || keyChannels < 0 || keyChannels > 2) {
            return makeError("INVALID_BLOCK", "Frames must be 1..4096 and channels 1..2");
        }
        if (channels != st.numChannels || keyChannels != st.keyChannels)
            return makeError("INVALID_BLOCK_LAYOUT", "Process channels must match the prepared bus layout");
        const int totalShmChannels = triRegion ? (channels + keyChannels + channels) : channels;
        const size_t expectedBytes = static_cast<size_t>(frames) * static_cast<size_t>(totalShmChannels) * sizeof(float);
        if (expectedBytes > kMaxShmBytes) {
            return makeError("SHM_LIMIT_EXCEEDED", "Exceeds 98304 bytes");
        }
        const auto shmName = req["shmName"].toString();
        if (shmName.isEmpty()) {
            return makeError("MISSING_SHM", "shmName is required");
        }
        int fd = ::shm_open(shmName.toRawUTF8(), O_RDWR, 0600);
        if (fd < 0) {
            return makeError("SHM_OPEN_FAILED", "Could not open POSIX shm");
        }
        struct stat shmStat{};
        if (::fstat(fd, &shmStat) != 0 || shmStat.st_size < static_cast<off_t>(expectedBytes)) {
            ::close(fd);
            return makeError("SHM_SIZE_MISMATCH", "POSIX shm backing size smaller than expectedBytes");
        }
        void* mapped = ::mmap(nullptr, expectedBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        ::close(fd);
        if (mapped == MAP_FAILED) {
            return makeError("SHM_MMAP_FAILED", "Could not mmap POSIX shm");
        }
        struct Mapping {
            void* data;
            size_t bytes;
            ~Mapping() { ::munmap(data, bytes); }
        } mapping { mapped, expectedBytes };
        if (!st.prepared || frames > st.maxBlockSize) {
            if (st.prepared) {
                st.instance->releaseResources();
                st.prepared = false;
            }
            st.maxBlockSize = std::max(st.maxBlockSize, frames);
            st.instance->prepareToPlay(st.sampleRate, st.maxBlockSize);
            st.prepared = true;
        }
        const auto* mappedPtr = static_cast<const float*>(mapped);
        (void)mappedPtr;
        auto* planar = static_cast<float*>(mapped);
        const int pluginInChannels = st.instance->getTotalNumInputChannels();
        const int pluginOutChannels = st.instance->getTotalNumOutputChannels();
        const bool useSidechain = triRegion && keyChannels > 0 && pluginInChannels >= (channels + keyChannels);
        const int bufChannels = std::max({
            channels,
            useSidechain ? (channels + keyChannels) : channels,
            pluginInChannels,
            pluginOutChannels,
        });
        juce::AudioBuffer<float> buf(bufChannels, frames);
        buf.clear();
        for (int c = 0; c < channels; ++c) {
            const int index = st.instance->getChannelIndexInProcessBlockBuffer(true, 0, c);
            if (index < 0 || index >= bufChannels) return makeError("INVALID_BUS_INDEX", "Invalid main input channel");
            std::memcpy(buf.getWritePointer(index), planar + static_cast<size_t>(c) * frames, static_cast<size_t>(frames) * sizeof(float));
        }
        if (useSidechain) {
            for (int k = 0; k < keyChannels; ++k) {
                const int index = st.instance->getChannelIndexInProcessBlockBuffer(true, 1, k);
                if (index < 0 || index >= bufChannels) return makeError("INVALID_BUS_INDEX", "Invalid sidechain channel");
                std::memcpy(buf.getWritePointer(index),
                            planar + static_cast<size_t>(channels + k) * frames,
                            static_cast<size_t>(frames) * sizeof(float));
            }
        }
        juce::MidiBuffer midi;
        st.instance->processBlock(buf, midi);
        const size_t outChannelBase = triRegion ? static_cast<size_t>(channels + keyChannels) : 0;
        int nonFinite = 0;
        for (int c = 0; c < channels; ++c) {
            const int index = st.instance->getChannelIndexInProcessBlockBuffer(false, 0, c);
            if (index < 0 || index >= bufChannels) return makeError("INVALID_BUS_INDEX", "Invalid main output channel");
            const float* rp = buf.getReadPointer(index);
            float* wp = planar + (outChannelBase + static_cast<size_t>(c)) * frames;
            for (int i = 0; i < frames; ++i) {
                float s = rp[i];
                if (!std::isfinite(s)) {
                    ++nonFinite;
                    s = 0.0f;
                }
                wp[i] = s;
            }
        }
        auto res = makeOk();
        res.getDynamicObject()->setProperty("frames", frames);
        res.getDynamicObject()->setProperty("channels", channels);
        res.getDynamicObject()->setProperty("layout", triRegion ? "tri_region" : "in_place");
        res.getDynamicObject()->setProperty("nonFiniteSamples", nonFinite);
        return res;
    }

    if (op == "reset") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        st.instance->reset();
        return makeOk();
    }

    if (op == "openEditor") {
        if (!st.instance) return makeError("NO_PLUGIN_LOADED", "Call load first");
        if (!st.instance->hasEditor()) return makeError("NO_EDITOR", "Plugin has no GUI editor");
        if (!st.editorWindow) {
            if (auto* ed = st.instance->createEditorAndMakeActive()) {
                st.editorWindow = std::make_unique<EditorWindow>(st.instance->getName(), ed);
            }
            if (!st.editorWindow) return makeError("NO_EDITOR", "Plugin did not create an editor");
        } else {
            st.editorWindow->setVisible(true);
        }
        return makeOk();
    }

    if (op == "closeEditor") {
        st.editorWindow.reset();
        return makeOk();
    }

    if (op == "release") {
        st.editorWindow.reset();
        if (st.instance) {
            if (st.prepared) st.instance->releaseResources();
            st.instance.reset();
            st.prepared = false;
        }
        return makeOk();
    }

    if (op == "shutdown") {
        st.editorWindow.reset();
        if (st.instance) {
            if (st.prepared) st.instance->releaseResources();
            st.instance.reset();
            st.prepared = false;
        }
        auto res = makeOk();
        res.getDynamicObject()->setProperty("bye", true);
        return res;
    }

    return makeError("UNKNOWN_OP", "Unknown op: " + op);
}

} // namespace

int main() {
    std::signal(SIGPIPE, SIG_IGN);
    ::setpgid(0, 0);
    juce::ScopedJuceInitialiser_GUI juceInit;
    WorkerState state;

    struct pollfd pfd{};
    pfd.fd = STDIN_FILENO;
    pfd.events = POLLIN;

    while (true) {
        int timeoutMs = state.editorWindow ? 10 : 250;
        int ready = ::poll(&pfd, 1, timeoutMs);
        if (ready > 0 && (pfd.revents & POLLIN)) {
            juce::var req;
            if (!readFrame(req)) break;
            juce::var resp;
            try { resp = handleOp(state, req); }
            catch (const std::exception& error) { resp = makeError("PLUGIN_EXCEPTION", error.what()); }
            catch (...) { resp = makeError("PLUGIN_EXCEPTION", "Unknown plugin exception"); }
            if (auto* object = resp.getDynamicObject()) {
                object->setProperty("seq", req["seq"]);
                const auto* token = std::getenv("AUDIOSTUDIO_LAUNCH_TOKEN");
                if (token == nullptr || std::strlen(token) == 0 || req["launchToken"].toString() == juce::String(token))
                    object->setProperty("launchToken", token == nullptr ? "" : token);
            }
            if (!writeFrame(resp)) break;
            if (req["op"].toString() == "shutdown" && static_cast<bool>(resp["ok"])) break;
        } else if (ready > 0 && (pfd.revents & (POLLHUP | POLLERR))) {
            break;
        }
        if (state.editorWindow) {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
        }
    }
    return 0;
}
