#define main workerProgramMain
#include "../../../../NativeWorkers/PluginWorker/src/main.cpp"
#undef main
#include <iostream>
#define CHECK(x) do { if (!(x)) { std::cerr << "FAILED " << __LINE__ << std::endl; return 1; } ++checks; } while(false)
int main() {
 int checks=0;juce::OwnedArray<juce::PluginDescription> d;
 auto* a=d.add(new juce::PluginDescription());a->name="Actual A";a->fileOrIdentifier="/tmp/Display.vst3";a->pluginFormatName="VST3";a->uniqueId=1;
 CHECK(selectDescription(d,"/tmp/Display.vst3","","")==0);
 CHECK(selectDescription(d,"/tmp/Display.vst3","Display","/tmp/Display.vst3")==0);
 CHECK(selectDescription(d,"/tmp/Display.vst3","Display",a->createIdentifierString())==0);
 CHECK(selectDescription(d,"/tmp/Display.vst3","Wrong",a->createIdentifierString())==-1);
 CHECK(selectDescription(d,"/tmp/Display.vst3","","unknown")==-1);
 auto* b=d.add(new juce::PluginDescription(*a));b->name="Actual B";b->uniqueId=2;
 CHECK(selectDescription(d,"/tmp/Display.vst3","","")==-1);
 CHECK(selectDescription(d,"/tmp/Display.vst3","Actual A","/tmp/Display.vst3")==-1);
 CHECK(selectDescription(d,"/tmp/Display.vst3","Actual A","")==0);
 CHECK(selectDescription(d,"/tmp/Display.vst3","",b->createIdentifierString())==1);
 CHECK(selectDescription(d,"/tmp/Display.vst3","Actual A",b->createIdentifierString())==-1);
 b->name="Actual A";CHECK(selectDescription(d,"/tmp/Display.vst3","Actual A","")==-2);
 std::cout << "REVIEW_NATIVE_CHECKS_EXECUTED=" << checks << std::endl;
}
