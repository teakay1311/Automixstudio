// Test-only plugin: never installed in a user plugin directory or shipped in the app.
#include <juce_audio_processors/juce_audio_processors.h>
#include <cstring>
class QAPlugin final : public juce::AudioProcessor {
public:
    QAPlugin() : AudioProcessor(BusesProperties().withInput("Input",juce::AudioChannelSet::stereo(),true).withOutput("Output",juce::AudioChannelSet::stereo(),true)) {
        gain=new juce::AudioParameterFloat(juce::ParameterID{"gain",1},"",0.f,1.f,.25f);
        addParameter(gain);
    }
    const juce::String getName() const override { return "AutoMix QA"; }
    void prepareToPlay(double,int) override {}
    void releaseResources() override {}
    bool isBusesLayoutSupported(const BusesLayout& layout) const override { return layout.getMainInputChannelSet()==juce::AudioChannelSet::stereo() && layout.getMainOutputChannelSet()==juce::AudioChannelSet::stereo(); }
    void processBlock(juce::AudioBuffer<float>& buffer,juce::MidiBuffer&) override { buffer.applyGain(gain->get()); }
    double getTailLengthSeconds() const override { return 0; }
    bool acceptsMidi() const override { return false; }
    bool producesMidi() const override { return false; }
    bool hasEditor() const override { return false; }
    juce::AudioProcessorEditor* createEditor() override { return nullptr; }
    int getNumPrograms() override { return 1; }
    int getCurrentProgram() override { return 0; }
    void setCurrentProgram(int) override {}
    const juce::String getProgramName(int) override { return {}; }
    void changeProgramName(int,const juce::String&) override {}
    void getStateInformation(juce::MemoryBlock& out) override { float value=gain->get();out.replaceAll(&value,sizeof value); }
    void setStateInformation(const void* data,int size) override {
        if (size==sizeof(float)) { float value;std::memcpy(&value,data,sizeof value);if(std::isfinite(value))gain->setValueNotifyingHost(value); }
    }
private:
    juce::AudioParameterFloat* gain{};
};
juce::AudioProcessor* JUCE_CALLTYPE createPluginFilter() { return new QAPlugin(); }
