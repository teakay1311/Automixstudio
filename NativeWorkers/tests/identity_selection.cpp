#define main workerProgramMain
#include "../PluginWorker/src/main.cpp"
#undef main
#include <cstring>
static int checks = 0;
#define CHECK(condition) do { ++checks; if (!(condition)) { std::cerr << "IDENTITY_CHECK_FAILED: " #condition << std::endl; return 73; } } while (false)
int main(int argc, char** argv) {
    if (argc == 2 && std::strcmp(argv[1], "--negative-control") == 0) {
        CHECK(false);
    }
    juce::OwnedArray<juce::PluginDescription> d;
    auto* a = d.add(new juce::PluginDescription());
    a->name="Class A"; a->fileOrIdentifier="/tmp/Fixture.vst3"; a->pluginFormatName="VST3"; a->uniqueId=1;
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Fixture","/tmp/Fixture.vst3")==0);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Fixture",a->createIdentifierString())==0);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Wrong",a->createIdentifierString())==-1);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","","unknown")==-1);
    auto* b = d.add(new juce::PluginDescription(*a)); b->name="Class B"; b->uniqueId=2;
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","","")==-1);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Class A","/tmp/Fixture.vst3")==-1);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Class A","")==0);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Class B",b->createIdentifierString())==1);
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Fixture",b->createIdentifierString())==-1);
    b->name="Class A";
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Class A","")==-2);
    b->uniqueId=1;
    CHECK(selectDescription(d,"/tmp/Fixture.vst3","Class A",a->createIdentifierString())==-2);
    if (checks != 11) return 74;
    std::cout << "PASS IDENTITY_CHECKS_EXECUTED=" << checks << std::endl;
}
