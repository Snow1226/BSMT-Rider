package com.github.fernthedev.bsmt_rider.helpers

import com.github.fernthedev.bsmt_rider.dialogue.BeatSaberReferencesDialogue
import com.github.fernthedev.bsmt_rider.settings.getBeatSaberSelectedDir
import com.github.fernthedev.bsmt_rider.xml.ReferenceXML
import com.intellij.openapi.application.ApplicationManager
import com.intellij.openapi.application.EDT
import com.intellij.openapi.application.readAction
import com.intellij.openapi.application.readActionBlocking
import com.intellij.openapi.command.WriteCommandAction
import com.intellij.openapi.components.Service
import com.intellij.openapi.components.service
import com.intellij.openapi.project.Project
import com.intellij.openapi.vfs.VfsUtil
import com.intellij.openapi.vfs.VirtualFile
import com.intellij.platform.backend.workspace.WorkspaceModel
import com.intellij.psi.PsiManager
import com.intellij.psi.xml.XmlFile
import com.intellij.psi.xml.XmlTag
import com.jetbrains.rdclient.util.idea.toIOFile
import com.jetbrains.rider.model.RdCustomLocation
import com.jetbrains.rider.model.RdProjectDescriptor
import com.jetbrains.rider.projectView.workspace.ProjectModelEntity
import com.jetbrains.rider.projectView.workspace.findProjectsByName
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.io.path.Path
import kotlin.io.path.nameWithoutExtension

@Service(Service.Level.PROJECT)
class BeatSaberReferenceManager(
    val project: Project, val scope: CoroutineScope
) {

    suspend fun askToAddReferences(projectName: String) {
        require(!ApplicationManager.getApplication().isDispatchThread)

        val projectData: ProjectModelEntity =
            WorkspaceModel.getInstance(project).findProjectsByName(projectName).first()
        val projectRdData: RdProjectDescriptor = projectData.descriptor as RdProjectDescriptor
        val projectLocation = projectRdData.location as RdCustomLocation

        val csprojFile: VirtualFile = readActionBlocking {
            VfsUtil.findFileByIoFile(File(projectLocation.customLocation.value), true)!!
        }

        val refs = readAction {
            val root = projectRoot(csprojFile)
            root.findSubTags("ItemGroup").flatMap { group ->
                group.findSubTags("Reference").mapNotNull { tag ->
                    tag.findFirstSubTag("HintPath")?.value?.trimmedText?.let { ReferenceXML(it, false) }
                }
            }
        }

        // Find beat saber dir
        val path = project.getBeatSaberSelectedDir()
            ?: throw IllegalAccessException("No user csproj file found ${project.projectFilePath}:${project.name}") // TODO: Make this get the beat saber dir from csproj.user?

        val managedPath = BeatSaberUtils.getAssembliesOfBeatSaber(path)
        var ipaPath = BeatSaberUtils.getModLoaderOfBeatSaber(path)
        val libsPath = BeatSaberUtils.getLibsOfBeatSaber(path)
        val pluginsPath = BeatSaberUtils.getPluginsOfBeatSaber(path)

        // Open dialog and block until closed
        val refsFromDialogue = withContext(Dispatchers.EDT) {
            val dialogue = BeatSaberReferencesDialogue(project, arrayOf(managedPath, ipaPath, libsPath, pluginsPath), refs)

            if (dialogue.showAndGet()) {
                dialogue.references
            } else {
                null
            }
        }

        if (refsFromDialogue.isNullOrEmpty()) return

        val pathWithOSSeparator = path.replace('/', File.separatorChar)
        val xmlRefsFromDialogue = refsFromDialogue.map {
            val hintPath = it.absolutePath.replace(pathWithOSSeparator, "\$(BeatSaberDir)")
            val private = false // TODO: should this be configurable?

            ReferenceXML(hintPath, private)
        }

        withContext(Dispatchers.EDT) {
            WriteCommandAction.runWriteCommandAction(project, "Add References", null, {
                // Resolve PSI again after the dialog, as the project file may have changed.
                val root = projectRoot(csprojFile)
                val group = root.findSubTags("ItemGroup").firstOrNull {
                    it.getAttribute("Condition") == null && it.findFirstSubTag("Reference") != null
                } ?: root.addSubTag(root.createChildTag("ItemGroup", root.namespace, null, false), false)

                for (ref in xmlRefsFromDialogue) {
                    val hint = requireNotNull(ref.stringHintPath)
                    val tag = group.createChildTag("Reference", group.namespace, null, false)
                    tag.setAttribute("Include", Path(hint).nameWithoutExtension)
                    tag.addSubTag(tag.createChildTag("HintPath", tag.namespace, null, false), false).value.text = hint
                    tag.addSubTag(tag.createChildTag("Private", tag.namespace, "false", false), false)
                    group.addSubTag(tag, false)
                }
            }, projectRoot(csprojFile).containingFile)
        }
        project.service<ProjectUtils>().refreshProjectManually(listOf(projectData), listOf(csprojFile.toIOFile()))
    }

    private fun projectRoot(file: VirtualFile): XmlTag =
        (PsiManager.getInstance(project).findFile(file) as? XmlFile)?.rootTag
            ?: error("Cannot read project XML: ${file.path}")
}
